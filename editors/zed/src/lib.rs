use zed_extension_api::{self as zed, settings::LspSettings};

struct Euphoria;

impl zed::Extension for Euphoria {
    fn new() -> Self {
        Self
    }

    fn language_server_command(
        &mut self,
        _server: &zed::LanguageServerId,
        worktree: &zed::Worktree,
    ) -> zed::Result<zed::Command> {
        let binary = LspSettings::for_worktree("euphoria-lsp", worktree)
            .ok()
            .and_then(|settings| settings.binary);
        let command = binary
            .as_ref()
            .and_then(|binary| binary.path.clone())
            .or_else(|| worktree.which("euphoria-lsp"))
            .ok_or_else(|| {
                "Set lsp.euphoria-lsp.binary.path in Zed to the Euphoria LSP executable.".to_string()
            })?;
        Ok(zed::Command {
            command,
            args: binary.and_then(|binary| binary.arguments).unwrap_or_else(|| vec!["--stdio".into()]),
            env: Vec::new(),
        })
    }

    fn language_server_initialization_options(
        &mut self,
        _server: &zed::LanguageServerId,
        worktree: &zed::Worktree,
    ) -> zed::Result<Option<zed::serde_json::Value>> {
        Ok(LspSettings::for_worktree("euphoria-lsp", worktree)
            .ok()
            .and_then(|settings| settings.initialization_options))
    }
}

zed::register_extension!(Euphoria);
