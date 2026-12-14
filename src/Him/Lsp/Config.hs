-- | Which language server serves a language, and how to find a project's
-- root (ADR lsp-client), and the settings it gets. Built in; the config
-- file's @[language-server.<language>]@ changes them ("Him.UserConfig").
module Him.Lsp.Config
  ( ServerConfig (..)
  , ServerTable
  , defaultServers
  , serverFor
  , server
  , settingsFor
  ) where

import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Him.Json (Value (..), key)
import Him.Language (Language (..))

data ServerConfig = ServerConfig
  { scCommand :: !FilePath
  , scArgs :: ![String]
  , scRoots :: ![FilePath]
  -- ^ Files that mark a project root (the nearest directory with one wins).
  , scLanguageId :: !Text
  -- ^ The LSP language id for @didOpen@.
  , scSettings :: !Value
  -- ^ The server's settings (an object, e.g. @{"haskell": {"formattingProvider":
  -- "fourmolu"}}@): its answer to @workspace/configuration@, and sent with
  -- @workspace/didChangeConfiguration@ when it starts.
  , scInitOptions :: !(Maybe Value)
  -- ^ @initializationOptions@ for @initialize@.
  , scFallbacks :: ![(FilePath, [String])]
  -- ^ Other servers for the language, with their arguments, tried in order
  -- when the command is not installed. A command with a @/@ is a path, where
  -- @~@ is the home directory and a @*@ directory is any one (the highest
  -- version first): Qt's installer puts @qmlls@ in @~/Qt/*/gcc_64/bin@.
  }
  deriving stock (Eq, Show)

-- | Servers by language name (the config file can change it).
type ServerTable = Map Text ServerConfig

serverFor :: ServerTable -> Language -> Maybe ServerConfig
serverFor table language = Map.lookup (langName language) table

-- | A server with no settings.
server :: FilePath -> [String] -> [FilePath] -> Text -> ServerConfig
server command args roots languageId = ServerConfig command args roots languageId (JObject []) Nothing []

-- | A server, else the others in order (whichever is installed first).
oneOf :: [(FilePath, [String])] -> [FilePath] -> Text -> ServerConfig
oneOf candidates roots languageId = case candidates of
  [] -> server "" [] roots languageId
  (command, args) : rest -> (server command args roots languageId) {scFallbacks = rest}

-- | The answer to a @workspace/configuration@ item: the settings under its
-- dotted section (all of them without one), or null.
settingsFor :: Value -> Maybe Text -> Value
settingsFor settings = \case
  Nothing -> settings
  Just section -> fromMaybe JNull (foldl (\v k -> v >>= key k) (Just settings) (T.splitOn "." section))

-- | The built-in servers: for each language the most used ones (after
-- Helix's @languages.toml@), the first installed one starting.
defaultServers :: ServerTable
defaultServers =
  Map.fromList
    [ ("haskell", server "haskell-language-server-wrapper" ["--lsp"] ["hie.yaml", "stack.yaml", "cabal.project", "package.yaml"] "haskell")
    , ("rust", server "rust-analyzer" [] ["Cargo.toml"] "rust")
    , ("c", clangd "c")
    , ("cpp", clangd "cpp")
    , ("c-sharp", oneOf [("csharp-ls", []), ("OmniSharp", ["--languageserver"]), ("roslyn-language-server", ["--stdio", "--autoLoadProjects"])] [] "csharp")
    , ("java", server "jdtls" [] ["pom.xml", "build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"] "java")
    , ("kotlin", oneOf [("kotlin-language-server", []), ("kotlin-lsp", ["--stdio"])] ["settings.gradle", "settings.gradle.kts", "build.gradle.kts", "pom.xml"] "kotlin")
    , ("go", gopls "go")
    , ("gomod", gopls "go.mod")
    , ("gowork", gopls "go.work")
    , ("python", oneOf [("pyright-langserver", ["--stdio"]), ("basedpyright-langserver", ["--stdio"]), ("pylsp", []), ("jedi-language-server", [])] ["pyproject.toml", "setup.py", "setup.cfg", "requirements.txt", "pyrightconfig.json"] "python")
    , ("javascript", ts "javascript")
    , ("jsx", ts "javascriptreact")
    , ("typescript", ts "typescript")
    , ("tsx", ts "typescriptreact")
    , ("swift", server "sourcekit-lsp" [] ["Package.swift"] "swift")
    , ("php", oneOf [("intelephense", ["--stdio"]), ("phpactor", ["language-server"])] ["composer.json"] "php")
    , ("ruby", oneOf [("ruby-lsp", []), ("solargraph", ["stdio"])] ["Gemfile"] "ruby")
    , ("scala", server "metals" [] ["build.sbt", "build.sc", "build.mill", "build.gradle", "pom.xml"] "scala")
    , ("dart", server "dart" ["language-server", "--client-id=him"] ["pubspec.yaml"] "dart")
    , ("r", server "R" ["--vanilla", "--no-echo", "-e", "languageserver::run()"] [] "r")
    , ("perl", server "perlnavigator" ["--stdio"] [] "perl")
    , ("lua", server "lua-language-server" [] [".luarc.json", ".luacheckrc", ".stylua.toml", "selene.toml"] "lua")
    , ("zig", server "zls" [] ["build.zig"] "zig")
    , ("nix", oneOf [("nil", []), ("nixd", [])] ["flake.nix"] "nix")
    , ("ocaml", server "ocamllsp" [] ["dune-project"] "ocaml")
    , ("elixir", oneOf [("elixir-ls", []), ("expert", ["--stdio"]), ("lexical", [])] ["mix.exs"] "elixir")
    , ("erlang", oneOf [("elp", ["server"]), ("erlang_ls", [])] ["rebar.config"] "erlang")
    , ("gleam", server "gleam" ["lsp"] ["gleam.toml"] "gleam")
    , ("elm", server "elm-language-server" [] ["elm.json"] "elm")
    , ("clojure", server "clojure-lsp" [] ["project.clj", "deps.edn", "shadow-cljs.edn", "bb.edn"] "clojure")
    , ("fsharp", server "fsautocomplete" [] [] "fsharp")
    , ("purescript", server "purescript-language-server" ["--stdio"] ["spago.yaml", "spago.dhall"] "purescript")
    , ("odin", server "ols" [] ["ols.json"] "odin")
    , ("nim", server "nimlangserver" [] [] "nim")
    , ("d", server "serve-d" [] ["dub.json", "dub.sdl"] "d")
    , ("fortran", server "fortls" ["--lowercase_intrinsics"] ["fpm.toml"] "fortran")
    , ("crystal", server "crystalline" ["--stdio"] ["shard.yml"] "crystal")
    , ("html", oneOf [("vscode-html-language-server", ["--stdio"]), ("superhtml", ["lsp"])] [] "html")
    , ("css", vscodeCss "css")
    , ("scss", vscodeCss "scss")
    , ("less", vscodeCss "less")
    , ("svelte", server "svelteserver" ["--stdio"] ["package.json"] "svelte")
    , ("graphql", server "graphql-lsp" ["server", "-m", "stream"] [] "graphql")
    , ("json", vscodeJson "json")
    , ("jsonc", vscodeJson "jsonc")
    , ("yaml", server "yaml-language-server" ["--stdio"] [] "yaml")
    , ("toml", oneOf [("taplo", ["lsp", "stdio"]), ("tombi", ["lsp"])] [] "toml")
    , ("xml", server "lemminx" [] [] "xml")
    , ("markdown", oneOf [("marksman", ["server"]), ("markdown-oxide", [])] [".marksman.toml"] "markdown")
    , ("latex", server "texlab" [] [] "latex")
    , ("bibtex", server "texlab" [] [] "bibtex")
    , ("typst", server "tinymist" [] [] "typst")
    , ("bash", server "bash-language-server" ["start"] [] "shellscript")
    , ("fish", server "fish-lsp" ["start"] [] "fish")
    , ("nu", server "nu" ["--lsp"] [] "nushell")
    , ("vim", server "vim-language-server" ["--stdio"] [] "vim")
    , ("cmake", oneOf [("neocmakelsp", ["stdio"]), ("cmake-language-server", [])] ["CMakePresets.json"] "cmake")
    , ("meson", server "mesonlsp" ["--lsp"] [] "meson")
    , ("starlark", server "starpls" [] ["MODULE.bazel", "WORKSPACE", "WORKSPACE.bazel"] "starlark")
    , ("just", server "just-lsp" [] [] "just")
    , ("dockerfile", oneOf [("docker-langserver", ["--stdio"]), ("docker-language-server", ["start", "--stdio"])] [] "dockerfile")
    , ("docker-compose", oneOf [("docker-compose-langserver", ["--stdio"]), ("docker-language-server", ["start", "--stdio"]), ("yaml-language-server", ["--stdio"])] [] "dockercompose")
    , ("hcl", terraform "terraform")
    , ("tfvars", terraform "terraform-vars")
    , ("protobuf", oneOf [("protols", []), ("buf", ["lsp", "serve", "--timeout", "0"])] ["buf.yaml"] "proto")
    , ("prisma", server "prisma-language-server" ["--stdio"] ["package.json"] "prisma")
    , ("jsonnet", server "jsonnet-language-server" ["-t", "--lint"] ["jsonnetfile.json"] "jsonnet")
    , ("sql", server "sqls" [] [] "sql")
    , ("qml", oneOf ((,[]) <$> ["qmlls", "qmlls6", "qmlls-qt6", "/usr/lib/qt6/bin/qmlls", "/usr/lib64/qt6/bin/qmlls", "/usr/lib/x86_64-linux-gnu/qt6/bin/qmlls", "/usr/lib/aarch64-linux-gnu/qt6/bin/qmlls", "~/Qt/*/gcc_64/bin/qmlls", "/opt/Qt/*/gcc_64/bin/qmlls", "~/Qt/*/macos/bin/qmlls"]) [".qmlls.ini", "CMakeLists.txt"] "qml")
    , ("glsl", server "glsl_analyzer" [] [] "glsl")
    , ("wgsl", server "wgsl-analyzer" [] [] "wgsl")
    , ("verilog", server "verible-verilog-ls" [] [] "verilog")
    , ("vhdl", server "vhdl_ls" [] ["vhdl_ls.toml"] "vhdl")
    , ("nasm", server "asm-lsp" [] [".asm-lsp.toml"] "nasm")
    ]
  where
    clangd = server "clangd" [] ["compile_commands.json", ".clangd", "compile_flags.txt", "CMakeLists.txt", "Makefile"]
    ts = server "typescript-language-server" ["--stdio"] ["tsconfig.json", "jsconfig.json", "package.json"]
    gopls = server "gopls" [] ["go.work", "go.mod"]
    vscodeCss = server "vscode-css-language-server" ["--stdio"] ["package.json"]
    vscodeJson = server "vscode-json-language-server" ["--stdio"] []
    terraform = server "terraform-ls" ["serve"] [".terraform"]
