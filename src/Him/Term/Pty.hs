{-# LANGUAGE ForeignFunctionInterface #-}

-- | A program on a pseudo-terminal (ADR terminal): the user's shell for
-- the on-board terminal. Its output is read on a thread and handed on as
-- text; keys are written as the bytes a terminal would send.
module Him.Term.Pty
  ( Pty
  , ptyProcess
  , startPty
  , writePty
  , resizePty
  , stopPty
  ) where

import Control.Concurrent (MVar, forkIO, modifyMVar_, newMVar, readMVar, threadDelay, withMVar)
import Control.Exception (SomeException, bracket, try)
import Control.Monad (unless, void, when)
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.ByteString.Unsafe (unsafeUseAsCStringLen)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Text.Encoding.Error (lenientDecode)
import Foreign.C.Error (eINTR, getErrno, throwErrno)
import Foreign.C.String (CString, newCString)
import Foreign.C.Types (CChar, CInt (..), CSize (..))
import Foreign.Marshal.Alloc (alloca, allocaBytes, free)
import Foreign.Marshal.Array (withArray0)
import Foreign.Ptr (Ptr, nullPtr, plusPtr)
import Foreign.Storable (peek)
import System.Environment (getEnvironment)
import System.Posix.IO (closeFd)
import System.Posix.Process (getProcessStatus)
import System.Posix.Signals (sigHUP, sigKILL, signalProcessGroup)
import System.Posix.Types (CPid (..), CSsize (..), Fd (..), ProcessID)

foreign import ccall safe "him_pty_spawn"
  c_spawn :: CString -> Ptr CString -> Ptr CString -> CString -> CInt -> CInt -> Ptr CInt -> IO CPid

foreign import ccall unsafe "him_pty_resize"
  c_resize :: CInt -> CInt -> CInt -> IO CInt

foreign import ccall safe "read"
  c_read :: CInt -> Ptr CChar -> CSize -> IO CSsize

foreign import ccall safe "write"
  c_write :: CInt -> Ptr CChar -> CSize -> IO CSsize

data Pty = Pty
  { ptyFd :: !Fd
  , ptyPid :: !ProcessID
  , -- | False once the fd is closed: a closed fd's number may be reused,
    -- so writes check it under the lock.
    ptyOpen :: !(MVar Bool)
  }

-- | Start a program (with arguments) on a pseudo-terminal of a size
-- (rows, columns), in a directory. Output goes to @output@ as it comes;
-- @exited@ gets the reason once it has ended. The program gets the
-- editor's environment, with an xterm terminal type.
startPty :: FilePath -> [String] -> FilePath -> (Int, Int) -> (Text -> IO ()) -> (Text -> IO ()) -> IO (Either Text Pty)
startPty program args dir (rows, cols) output exited = do
  env0 <- getEnvironment
  let env =
        [("TERM", "xterm-256color"), ("COLORTERM", "truecolor")]
          <> [kv | kv@(k, _) <- env0, k `notElem` ["TERM", "COLORTERM", "COLUMNS", "LINES"]]
  started <- try @SomeException $ withStrings (program : args) $ \argv ->
    withStrings [k <> "=" <> v | (k, v) <- env] $ \envp ->
      bracket (newCString program) free $ \path ->
        bracket (newCString dir) free $ \cdir ->
          alloca $ \masterPtr -> do
            pid <- c_spawn path argv envp cdir (fromIntegral (max 1 rows)) (fromIntegral (max 1 cols)) masterPtr
            when (pid < 0) (throwErrno program)
            master <- peek masterPtr
            pure (Fd master, pid)
  case started of
    Left e -> pure (Left (T.pack program <> ": " <> T.pack (show e)))
    Right (fd, pid) -> do
      open <- newMVar True
      let loop decode = do
            chunk <- readChunk fd
            if BS.null chunk
              then do
                modifyMVar_ open $ \_ -> False <$ try @SomeException (closeFd fd)
                status <- try @SomeException (getProcessStatus True False pid)
                exited (either (const "exited") (maybe "exited" (T.pack . show)) status)
              else do
                let TE.Some text _ decode' = decode chunk
                unless (T.null text) (output text)
                loop decode'
      _ <- forkIO (loop (TE.streamDecodeUtf8With lenientDecode))
      pure (Right (Pty fd pid open))

-- | The program's process id.
ptyProcess :: Pty -> Int
ptyProcess = fromIntegral . ptyPid

-- | Read what is there (blocking); empty at the end (on Linux, reading
-- the master once the program and its children have closed the terminal
-- fails with EIO).
readChunk :: Fd -> IO ByteString
readChunk (Fd fd) = allocaBytes size $ \p -> do
  let go = do
        n <- c_read fd p (fromIntegral size)
        if n < 0
          then do
            errno <- getErrno
            if errno == eINTR then go else pure BS.empty
          else BS.packCStringLen (p, fromIntegral n)
  go
  where
    size = 65536

-- | Send bytes; a program that is gone is ignored.
writePty :: Pty -> ByteString -> IO ()
writePty pty bytes =
  void . try @SomeException $ withMVar (ptyOpen pty) $ \open ->
    when open $ unsafeUseAsCStringLen bytes $ \(p, len) ->
      let Fd fd = ptyFd pty
          go off
            | off >= len = pure ()
            | otherwise = do
                n <- c_write fd (p `plusPtr` off) (fromIntegral (len - off))
                if n < 0
                  then do
                    errno <- getErrno
                    when (errno == eINTR) (go off)
                  else go (off + fromIntegral n)
       in go 0

-- | Tell the program the terminal's new size (rows, columns).
resizePty :: Pty -> (Int, Int) -> IO ()
resizePty pty (rows, cols) =
  void . try @SomeException $ withMVar (ptyOpen pty) $ \open ->
    when open $ do
      let Fd fd = ptyFd pty
      void (c_resize fd (fromIntegral (max 1 rows)) (fromIntegral (max 1 cols)))

-- | Hang up: the shell and what it runs get SIGHUP (as when a terminal
-- window closes), and SIGKILL if they are still there a moment later.
stopPty :: Pty -> IO ()
stopPty pty = do
  void (try @SomeException (signalProcessGroup sigHUP (ptyPid pty)))
  void . forkIO $ do
    threadDelay 1000000
    open <- readMVar (ptyOpen pty)
    when open (void (try @SomeException (signalProcessGroup sigKILL (ptyPid pty))))

withStrings :: [String] -> (Ptr CString -> IO a) -> IO a
withStrings strings act = go strings []
  where
    go [] acc = withArray0 nullPtr (reverse acc) act
    go (s : rest) acc = bracket (newCString s) free (\c -> go rest (c : acc))
