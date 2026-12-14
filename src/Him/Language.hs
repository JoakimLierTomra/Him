-- | Languages: how a file's language is recognised, and what each
-- syntax provider calls it (ADR syntax-providers). The table is built in; a config file
-- can extend it later.
module Him.Language
  ( Language (..)
  , languages
  , detectLanguage
  , grammarFor
  ) where

import Control.Applicative ((<|>))
import Data.List (find)
import Data.Text (Text)
import Data.Text qualified as T
import Him.Indent (IndentHint (..), noHint)
import System.FilePath (takeExtension, takeFileName)

data Language = Language
  { langName :: !Text
  , langExtensions :: ![Text]
  -- ^ Without the dot.
  , langFileNames :: ![Text]
  -- ^ Whole file names; a @*@ matches any run of characters
  -- (@Dockerfile.*@).
  , langShebangs :: ![Text]
  -- ^ Interpreter names, e.g. @python3@.
  , langGrammars :: ![(Text, Text)]
  -- ^ Per provider (@"tree-sitter"@, later @"textmate"@): its name for
  -- the grammar.
  , langLineComment :: !(Maybe Text)
  -- ^ What starts a comment to the end of the line (@--@).
  , langBlockComment :: !(Maybe (Text, Text))
  -- ^ What opens and closes a block comment (@{-@, @-}@).
  , langIndent :: !IndentHint
  -- ^ The language's custom indentation, for files that do not show
  -- theirs ("Him.Indent").
  }
  deriving stock (Eq, Show)

-- | What a provider calls a language's grammar, if it has one.
grammarFor :: Text -> Language -> Maybe Text
grammarFor provider = lookup provider . langGrammars

lang :: Text -> [Text] -> [Text] -> [Text] -> Text -> Maybe Text -> Maybe (Text, Text) -> Language
lang name exts files shebangs grammar line block =
  Language name exts files shebangs [("tree-sitter", grammar)] line block noHint

spaces :: Int -> Language -> Language
spaces n l = l {langIndent = IndentHint (Just False) (Just n)}

tabs :: Language -> Language
tabs l = l {langIndent = IndentHint (Just True) Nothing}

cStyle :: Maybe (Text, Text)
cStyle = Just ("/*", "*/")

markup :: Maybe (Text, Text)
markup = Just ("<!--", "-->")

-- | The built-in languages: names, file types, comments, indentation and
-- grammars from Helix's @languages.toml@ (the query directories are named
-- after the language). On a tie the first one wins, so the more common
-- language of a file type comes first.
languages :: [Language]
languages =
  [ spaces 2 $ lang "haskell" ["hs", "hs-boot", "hsc"] [] ["runhaskell", "runghc"] "haskell" (Just "--") (Just ("{-", "-}"))
  , spaces 4 $ lang "rust" ["rs"] [] ["rust-script", "cargo"] "rust" (Just "//") cStyle
  , spaces 2 $ lang "c" ["c"] [] [] "c" (Just "//") cStyle
  , spaces 2 $ lang "cpp" ["cc", "hh", "c++", "cpp", "hpp", "h", "ipp", "tpp", "cxx", "hxx", "ixx", "txx", "ino", "cu", "cuh", "cppm", "h++", "ii", "inl"] [".hpp.in", ".h.in"] [] "cpp" (Just "//") cStyle
  , tabs $ lang "c-sharp" ["cs", "csx", "cake"] [] [] "c-sharp" (Just "//") cStyle
  , spaces 2 $ lang "java" ["java", "jav", "pde"] [] [] "java" (Just "//") cStyle
  , spaces 4 $ lang "kotlin" ["kt", "kts"] [] [] "kotlin" (Just "//") cStyle
  , tabs $ lang "go" ["go"] [] [] "go" (Just "//") cStyle
  , spaces 4 $ lang "python" ["py", "pyi", "py3", "pyw", "ptl", "rpy", "cpy", "ipy", "pyt"] [".python_history", ".pythonstartup", ".pythonrc", "*SConstruct", "*SConscript", "*sconstruct"] ["python", "uv"] "python" (Just "#") Nothing
  , spaces 2 $ lang "javascript" ["js", "mjs", "cjs", "rules", "es6", "pac", "gs"] [".node_repl_history", "jakefile"] ["node"] "javascript" (Just "//") cStyle
  , spaces 2 $ lang "typescript" ["ts", "mts", "cts"] [] ["deno", "bun", "ts-node"] "typescript" (Just "//") cStyle
  , spaces 2 $ lang "tsx" ["tsx"] [] [] "tsx" (Just "//") cStyle
  , spaces 2 $ lang "jsx" ["jsx"] [] [] "javascript" (Just "//") cStyle
  , spaces 2 $ lang "swift" ["swift", "swiftinterface"] [] [] "swift" (Just "//") cStyle
  , spaces 4 $ lang "php" ["php", "inc", "php4", "php5", "phtml", "ctp"] [] ["php"] "php" (Just "//") (Just ("/**", "*/"))
  , spaces 2 $ lang "ruby" ["rb", "rake", "irb", "gemspec", "rabl", "jbuilder", "jb", "podspec", "rjs", "rbi", "rbs"] ["rakefile", "gemfile", "Rakefile", "Gemfile", "Podfile", "Vagrantfile", "Brewfile", "*.Brewfile", "Guardfile", "Capfile", "Cheffile", "Hobofile", "Appraisals", "Rantfile", "Berksfile", "Berksfile.lock", "Thorfile", "Puppetfile", "Fastfile", "Appfile", "Deliverfile", "Matchfile", "Scanfile", "Snapfile", "Gymfile", ".irbrc", ".simplecov"] ["ruby"] "ruby" (Just "#") Nothing
  , spaces 2 $ lang "scala" ["scala", "sbt", "sc"] [] [] "scala" (Just "//") cStyle
  , spaces 2 $ lang "dart" ["dart"] [] [] "dart" (Just "//") cStyle
  , spaces 2 $ lang "r" ["r"] [".Rprofile", "Rprofile.site", ".RHistory", ".radian_profile"] ["r", "R"] "r" (Just "#") Nothing
  , spaces 4 $ lang "julia" ["jl"] [] ["julia"] "julia" (Just "#") (Just ("#=", "=#"))
  , spaces 2 $ lang "perl" ["pl", "pm", "t", "psgi", "raku", "rakumod", "rakutest", "rakudoc", "nqp", "p6", "pl6", "pm6"] ["latexmkrc", ".latexmkrc"] ["perl"] "perl" (Just "#") Nothing
  , spaces 2 $ lang "lua" ["lua", "rockspec"] [] ["lua", "luajit"] "lua" (Just "--") (Just ("--[[", "--]]"))
  , spaces 4 $ lang "zig" ["zig", "zon"] [] [] "zig" (Just "//") Nothing
  , spaces 2 $ lang "nix" ["nix"] [] [] "nix" (Just "#") cStyle
  , spaces 2 $ lang "ocaml" ["ml"] [] ["ocaml", "ocamlrun", "ocamlscript"] "ocaml" Nothing (Just ("(*", "*)"))
  , spaces 2 $ lang "elixir" ["ex", "exs"] ["mix.lock"] ["elixir"] "elixir" (Just "#") Nothing
  , spaces 4 $ lang "erlang" ["erl", "hrl", "app"] ["rebar.config", "rebar.lock", "*.app.src"] ["escript"] "erlang" (Just "%%") Nothing
  , spaces 2 $ lang "gleam" ["gleam"] [] [] "gleam" (Just "//") Nothing
  , spaces 4 $ lang "elm" ["elm"] [] [] "elm" (Just "--") (Just ("{-", "-}"))
  , spaces 2 $ lang "clojure" ["clj", "cljs", "cljc", "clje", "cljr", "cljx", "edn", "boot"] [] [] "clojure" (Just ";") Nothing
  , spaces 4 $ lang "fsharp" ["fs", "fsx", "fsi", "fsscript"] [] [] "fsharp" (Just "//") (Just ("(*", "*)"))
  , spaces 2 $ lang "haskell-literate" ["lhs"] [] ["runhaskell", "stack"] "haskell-literate" (Just "--") (Just ("{-", "-}"))
  , spaces 2 $ lang "cabal" ["cabal"] [] [] "cabal" (Just "--") Nothing
  , spaces 2 $ lang "purescript" ["purs"] [] [] "purescript" (Just "--") (Just ("{-", "-}"))
  , spaces 2 $ lang "dhall" ["dhall"] [] [] "dhall" (Just "--") (Just ("{-", "-}"))
  , tabs $ lang "odin" ["odin"] [] [] "odin" (Just "//") cStyle
  , spaces 2 $ lang "nim" ["nim", "nims", "nimble"] [] [] "nim" (Just "#") (Just ("#[", "]#"))
  , spaces 4 $ lang "d" ["d", "dd"] [] [] "d" (Just "//") cStyle
  , spaces 4 $ lang "fortran" ["f", "for", "f90", "f95", "f03"] [] [] "fortran" (Just "!") Nothing
  , spaces 2 $ lang "crystal" ["cr"] [] [] "crystal" (Just "#") Nothing
  , spaces 4 $ lang "solidity" ["sol"] [] [] "solidity" (Just "//") cStyle
  , spaces 2 $ lang "html" ["html", "htm", "shtml", "xhtml", "xht", "jsp", "asp", "aspx", "jshtm", "volt", "rhtml", "cshtml"] [] [] "html" Nothing markup
  , spaces 2 $ lang "css" ["css"] [] [] "css" Nothing cStyle
  , spaces 2 $ lang "scss" ["scss"] [] [] "scss" Nothing cStyle
  , spaces 2 $ lang "less" ["less"] [] [] "less" Nothing cStyle
  , spaces 2 $ lang "vue" ["vue"] [] [] "vue" Nothing markup
  , spaces 2 $ lang "svelte" ["svelte"] [] [] "svelte" Nothing markup
  , spaces 2 $ lang "astro" ["astro"] [] [] "astro" Nothing markup
  , spaces 2 $ lang "graphql" ["gql", "graphql", "graphqls"] [] [] "graphql" (Just "#") (Just ("\"\"\"", "\"\"\""))
  , spaces 2 $ lang "markdown" ["md", "livemd", "markdown", "mdx", "mkd", "mkdn", "mdwn", "mdown", "markdn", "mdtxt", "mdtext", "workbook"] ["PULLREQ_EDITMSG"] [] "markdown" Nothing markup
  , tabs $ lang "latex" ["tex", "dtx", "ins", "sty", "cls", "rd", "bbx", "cbx"] [] [] "latex" (Just "%") Nothing
  , tabs $ lang "bibtex" ["bib"] [] [] "bibtex" (Just "%") Nothing
  , spaces 2 $ lang "typst" ["typst", "typ"] [] [] "typst" (Just "//") cStyle
  , lang "rst" ["rst"] [] [] "rst" (Just "..") Nothing
  , spaces 2 $ lang "org" ["org"] [] [] "org" Nothing Nothing
  , spaces 2 $ lang "xml" ["ascx", "atom", "axaml", "axml", "bpmn", "checkstyle", "cpt", "csl", "dita", "ditamap", "dtml", "fods", "fodt", "fxml", "gir", "glif", "gml", "gpx", "iml", "isml", "itermcolors", "jmx", "kml", "launch", "menu", "mobileconfig", "mpd", "musicxml", "mxml", "ncx", "nuspec", "opml", "osc", "osm", "plist", "policy", "pproj", "pt", "publishsettings", "pubxml", "rbxlx", "rbxmx", "resx", "rng", "rss", "shproj", "smil", "storyboard", "svg", "terminal", "tld", "tmx", "ui", "vcxproj", "wixproj", "wsdl", "wxi", "wxs", "xaml", "xbl", "xib", "xlf", "xliff", "xml", "xmp", "xoml", "xpdl", "xrc", "xsd", "xsl", "xul", "qrc"] ["*.csproj.user", "*.pubxml.user", "*.vbproj.user", "*.vcxproj.filters"] [] "xml" Nothing markup
  , spaces 2 $ lang "json" ["json", "arb", "ipynb", "geojson", "gltf", "webmanifest", "jsonl", "avsc", "ldtk", "ldtkl", "code-workspace", "tfstate"] ["flake.lock", ".babelrc", ".bowerrc", ".jscrc", "*.js.map", "*.ts.map", "*.css.map", ".jslintrc", ".vuerc", "composer.lock", ".watchmanconfig", ".swift-format", "devenv.lock", "devbox.lock", "manifest.lock", "deno.lock", "*.tfstate.backup"] [] "json" Nothing Nothing
  , spaces 2 $ lang "jsonc" ["jsonc"] ["bun.lock", ".devcontainer.json", "devcontainer.json"] [] "json" (Just "//") cStyle
  , spaces 4 $ lang "json5" ["json5"] [] [] "json5" (Just "//") Nothing
  , spaces 2 $ lang "yaml" ["yml", "yaml", "bu"] [".prettierrc", ".clangd", ".clang-format", ".clang-tidy", "yarn.lock", ".stylelintrc", ".puppeteerrc"] [] "yaml" (Just "#") Nothing
  , spaces 2 $ lang "toml" ["toml"] ["Cargo.lock", "pdm.lock", "poetry.lock", "uv.lock", "containers.conf", "mounts.conf", "policy.conf", "registries.conf", "storage.conf", "staticcheck.conf"] [] "toml" (Just "#") Nothing
  , lang "properties" ["properties", "prefs"] [] [] "properties" (Just "#") Nothing
  , tabs $ lang "ini" ["ini", "desktop", "cfg", "directory"] ["mimeapps.list", ".editorconfig", ".npmrc", "hgrc", "npmrc", "rclone.conf", ".wslconfig", ".buckconfig", ".buckconfig.local"] [] "ini" (Just "#") Nothing
  , lang "csv" ["csv"] [] [] "csv" Nothing Nothing
  , tabs $ lang "env" [] [".env", ".env.*", ".envrc", ".envrc.*", "_environment", "_environment-*", "_environment.local", "_environment.required", ".bazeliskrc", ".gitlab-ci-local-env"] [] "bash" (Just "#") Nothing
  , lang "kdl" ["kdl"] [] [] "kdl" (Just "//") cStyle
  , spaces 4 $ lang "ron" ["ron"] [] [] "ron" (Just "//") cStyle
  , spaces 2 $ lang "bash" ["sh", "bash", "ash", "dash", "ksh", "mksh", "zsh", "zshenv", "zlogin", "zlogout", "zprofile", "zshrc", "eclass", "ebuild", "bazelrc", "renviron", "zsh-theme", "cshrc", "tcshrc", "bashrc_apple_terminal", "zshrc_apple_terminal"] [".bashrc", ".zshrc", ".profile", "PKGBUILD", ".tmux.conf", "tmux.conf", ".sh_history", ".bash_history", ".bash_login", ".bash_logout", ".bash_profile", ".zshenv", ".zlogin", ".zlogout", ".zprofile", ".zimrc", "APKBUILD", ".bash_aliases", "bash_completion", ".Renviron", ".xprofile", ".xsession", ".xsessionrc", ".yashrc", ".yash_profile", ".hushlogin", ".xinitrc", "xinitrc", ".xserverrc", "xserverrc", "direnvrc"] ["sh", "bash", "dash", "zsh"] "bash" (Just "#") Nothing
  , spaces 4 $ lang "fish" ["fish"] [] ["fish"] "fish" (Just "#") Nothing
  , spaces 2 $ lang "nu" ["nu", "nuon"] [] ["nu"] "nu" (Just "#") Nothing
  , spaces 4 $ lang "powershell" ["ps1", "psm1", "psd1", "pscc", "psrc"] [] ["pwsh", "powershell"] "powershell" (Just "#") (Just ("<#", "#>"))
  , tabs $ lang "vim" ["vim"] [".vimrc", ".nvimrc", ".exrc"] [] "vim" (Just "\"") Nothing
  , spaces 2 $ lang "awk" ["awk", "gawk", "nawk", "mawk"] [] [] "awk" (Just "#") Nothing
  , spaces 4 $ lang "tcl" ["tcl"] [] ["tclsh", "tclish", "jimsh", "wish"] "tcl" (Just "#") Nothing
  , lang "elisp" ["el"] [] [] "elisp" (Just ";") Nothing
  , spaces 2 $ lang "scheme" ["ss", "scm", "sld"] [] ["scheme", "guile", "chicken"] "scheme" (Just ";") (Just ("#|", "|#"))
  , spaces 2 $ lang "common-lisp" ["lisp", "asd", "cl", "l", "lsp", "ny", "podsl", "ros", "sexp"] [] ["lisp", "sbcl", "ccl", "clisp", "ecl"] "commonlisp" (Just ";") Nothing
  , spaces 2 $ lang "racket" ["rkt", "rktd", "rktl", "scrbl", "zuo"] [] ["racket", "zuo"] "scheme" (Just ";") (Just ("#|", "|#"))
  , tabs $ lang "make" ["make", "mk", "mak"] ["Makefile", "makefile", "GNUmakefile", "OCamlMakefile"] ["make", "gmake"] "make" (Just "#") Nothing
  , spaces 2 $ lang "cmake" ["cmake"] ["CMakeLists.txt"] [] "cmake" (Just "#") (Just ("#[[", "]]"))
  , spaces 2 $ lang "meson" [] ["meson.build", "meson.options", "meson_options.txt"] [] "meson" (Just "#") Nothing
  , spaces 4 $ lang "starlark" ["bzl", "bazel", "star", "bxl"] ["BUILD", "BUCK", "BUILD.*", "WORKSPACE", "WORKSPACE.bzlmod", "PACKAGE"] [] "python" (Just "#") Nothing
  , spaces 4 $ lang "just" ["just"] ["justfile", "Justfile", ".justfile", ".Justfile"] [] "just" (Just "#") Nothing
  , spaces 2 $ lang "msbuild" ["proj", "vbproj", "csproj", "fsproj", "targets", "props"] [] [] "xml" Nothing markup
  , tabs $ lang "gomod" [] ["go.mod"] [] "gomod" (Just "//") Nothing
  , tabs $ lang "gowork" [] ["go.work"] [] "gowork" (Just "//") Nothing
  , spaces 2 $ lang "dockerfile" ["dockerfile", "containerfile"] ["Dockerfile", "Dockerfile.*", "dockerfile", "dockerfile.*", "Containerfile", "Containerfile.*", "containerfile", "containerfile.*"] [] "dockerfile" (Just "#") Nothing
  , spaces 2 $ lang "docker-compose" [] ["docker-compose.yaml", "docker-compose.yml", "compose.yaml", "compose.yml"] [] "yaml" (Just "#") Nothing
  , spaces 2 $ lang "hcl" ["hcl", "tf", "nomad"] [] [] "hcl" (Just "#") cStyle
  , spaces 2 $ lang "tfvars" ["tfvars"] [] [] "hcl" (Just "#") cStyle
  , spaces 2 $ lang "protobuf" ["proto"] [] [] "proto" (Just "//") cStyle
  , spaces 2 $ lang "prisma" ["prisma"] [] [] "prisma" (Just "//") Nothing
  , spaces 2 $ lang "jsonnet" ["libsonnet", "jsonnet"] [] [] "jsonnet" (Just "//") cStyle
  , spaces 4 $ lang "qml" ["qml"] [] [] "qmljs" (Just "//") cStyle
  , spaces 4 $ lang "glsl" ["glsl", "vert", "tesc", "tese", "geom", "frag", "comp"] [] [] "glsl" (Just "//") cStyle
  , spaces 4 $ lang "wgsl" ["wgsl"] [] [] "wgsl" (Just "//") cStyle
  , spaces 2 $ lang "verilog" ["v", "vh"] [] [] "verilog" (Just "//") cStyle
  , spaces 2 $ lang "vhdl" ["vhd", "vhdl"] [] [] "vhdl" (Just "--") Nothing
  , spaces 2 $ lang "matlab" ["m"] [] ["octave-cli", "matlab"] "matlab" (Just "%") Nothing
  , spaces 8 $ lang "nasm" ["asm", "s", "nasm"] [] [] "nasm" (Just ";") Nothing
  , spaces 2 $ lang "llvm" ["ll"] [] [] "llvm" (Just ";") Nothing
  , tabs $ lang "devicetree" ["dts", "dtsi"] [] [] "devicetree" (Just "//") cStyle
  , spaces 4 $ lang "git-commit" [] ["COMMIT_EDITMSG", "MERGE_MSG", "TAG_EDITMSG"] [] "gitcommit" (Just "#") Nothing
  , tabs $ lang "git-rebase" [] ["git-rebase-todo"] [] "git-rebase" (Just "#") Nothing
  , tabs $ lang "git-config" ["gitconfig"] [".gitmodules", "gitconfig", ".gitconfig", "config.worktree", ".lfsconfig"] [] "git-config" (Just "#") Nothing
  , lang "git-ignore" [] [".gitignore_global", ".ignore", "CODEOWNERS", ".*ignore", ".git-blame-ignore-revs"] [] "gitignore" (Just "#") Nothing
  , lang "git-attributes" [] [".gitattributes"] [] "gitattributes" (Just "#") Nothing
  , spaces 2 $ lang "diff" ["diff", "patch", "rej"] [] [] "diff" (Just "#") Nothing
  , spaces 4 $ lang "sql" ["sql", "dsql"] [] [] "sql" (Just "--") cStyle
  , spaces 4 $ lang "nginx" [] ["nginx.conf"] [] "nginx" (Just "#") Nothing
  , lang "systemd" ["service", "automount", "device", "mount", "nspawn", "path", "scope", "slice", "socket", "swap", "target", "timer", "container", "kube", "network", "volume", "build", "image"] [] [] "ini" (Just "#") Nothing
  , lang "po" ["po", "pot"] [] [] "po" (Just "#") Nothing
  , lang "pip-requirements" [] ["requirements.txt", "constraints.txt"] [] "requirements" Nothing Nothing
  ]

-- | A file's language, from its name, else from a @#!@ first line.
detectLanguage :: [Language] -> FilePath -> Text -> Maybe Language
detectLanguage table path firstLine =
  byName <|> byExtension <|> byShebang
  where
    name = T.pack (takeFileName path)
    ext = T.toLower (T.drop 1 (T.pack (takeExtension path)))
    byName = find (any (`globMatch` name) . langFileNames) table
    byExtension = if T.null ext then Nothing else find ((ext `elem`) . langExtensions) table
    byShebang = do
      rest <- T.stripPrefix "#!" firstLine
      let ws = T.words rest
          interpreter = case ws of
            (env : arg : _) | "env" `T.isSuffixOf` env -> arg
            (prog : _) -> T.takeWhileEnd (/= '/') prog
            [] -> ""
          base = T.dropWhileEnd (\c -> c == '.' || (c >= '0' && c <= '9')) interpreter
      find (\l -> interpreter `elem` langShebangs l || base `elem` langShebangs l) table

-- | Whether a name matches a pattern where @*@ stands for any text.
globMatch :: Text -> Text -> Bool
globMatch pattern name = case T.splitOn "*" pattern of
  [exact] -> exact == name
  first : rest -> maybe False (go rest) (T.stripPrefix first name)
  [] -> False
  where
    go [lastPart] t = lastPart `T.isSuffixOf` t
    go (part : more) t = case T.breakOn part t of
      (_, found) | T.null part -> go more t
                 | T.null found -> False
                 | otherwise -> go more (T.drop (T.length part) found)
    go [] _ = True
