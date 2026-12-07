# Started by bin/eli_launcher.ps1 (Windows). The code lives in a file because elixir.bat
# cannot pass parentheses in an -e argument through cmd.exe safely.
#
# Inside a Mix project (eli -S mix), Mix (1.15+) prunes code paths that are not
# OTP, Elixir or project deps, so Eli's own beams are added here, after Mix has
# set the project up.
Code.prepend_path(System.fetch_env!("ELI_EBIN"))
Eli.main(if System.get_env("ELI_MIX") == "1", do: [], else: System.argv())
