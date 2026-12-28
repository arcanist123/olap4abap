#!/usr/bin/env bash
# Sync the ABAP package between an SAP system and this repository.
#
#   scripts/sap-sync.sh ping    check connection and show the package
#   scripts/sap-sync.sh pull    SAP -> repo: export the package into src/ with vsp (abapGit's own serializer on the
#                               system) - overwrites src/
#   scripts/sap-sync.sh push    repo -> SAP: import src/ with vsp (abapGit's own deserializer on the system, as a
#                               background job), tables too, and activate - creates the package if it is a missing
#                               local one, overwrites objects
#
# push never deletes: an object that is in SAP but not in src/ stays. abapGit refuses the whole import if a changed
# table would lose data.
#
# Git is the only thing that writes to the remote: after `pull`, review `git diff` and commit from here.
# The connection is the one of the MCP server `vsp` in .mcp.json (git-ignored), its vsp binary too; a .env.sap
# (SAP_ASHOST, SAP_PORT, ...) or, without either file, the environment is used instead.
# Needs: bash (Git Bash on Windows), python, vsp (another binary: VSP=/path/to/vsp), unzip (pull).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

ENV_FILE="${SAP_ENV_FILE:-$ROOT/.env.sap}"
if [ -f "$ENV_FILE" ]; then
  set -a
  # shellcheck disable=SC1090
  . "$ENV_FILE"
  set +a
elif [ -f "$ROOT/.mcp.json" ]; then
  # prints the settings as quoted shell assignments; the password only goes into this shell's environment
  settings="$(python - "$ROOT/.mcp.json" <<'EOF'
import json, shlex, sys, urllib.parse
server = json.load(open(sys.argv[1], encoding="utf-8-sig")).get("mcpServers", {}).get("vsp")
if not server:
    sys.exit("error: no MCP server 'vsp' in .mcp.json")
env, args = server.get("env", {}), server.get("args", [])
def setting(name, *flags):
    for k, arg in enumerate(args):
        for flag in flags:
            if arg == flag and k + 1 < len(args):
                return args[k + 1]
            if arg.startswith(flag + "="):
                return arg[len(flag) + 1:]
    return env.get(name, "")
url = urllib.parse.urlsplit(setting("SAP_URL", "--url", "--service"))
values = {
    "SAP_ASHOST": url.hostname or "",
    "SAP_PORT": str(url.port or ""),
    "SAP_USE_SSL": "true" if url.scheme == "https" else "false",
    "SAP_SKIP_SSL_VALIDATION": "true" if "--insecure" in args or env.get("SAP_INSECURE") == "true" else "false",
    "SAP_CLIENT": setting("SAP_CLIENT", "--client") or "001",
    "SAP_USER": setting("SAP_USER", "--user", "-u"),
    "SAP_PASSWORD": setting("SAP_PASSWORD", "--password", "--pass", "-p"),
    "MCP_VSP": server.get("command", "").replace("\\", "/"),
}
sys.stdout.buffer.write("".join(f"{k}={shlex.quote(v)}\n" for k, v in values.items()).encode())
EOF
)"
  eval "$settings"
  VSP="${VSP:-$MCP_VSP}"
fi

die() { echo "error: $*" >&2; exit 1; }

: "${SAP_ASHOST:?no SAP_ASHOST: set up the MCP server vsp in .mcp.json, or .env.sap}"
: "${SAP_CLIENT:?no SAP_CLIENT: set up the MCP server vsp in .mcp.json, or .env.sap}"
: "${SAP_USER:?no SAP_USER: set up the MCP server vsp in .mcp.json, or .env.sap}"
: "${SAP_PASSWORD:?no SAP_PASSWORD: set up the MCP server vsp in .mcp.json, or .env.sap}"
export SAP_PASSWORD   # vsp reads it from the environment, so it never appears on a command line

PACKAGE_DEFAULT='$ZZXXMLA1'
PACKAGE="${SAP_PACKAGE:-$PACKAGE_DEFAULT}"
SRC_DIR="src"

# vsp takes the system from SAP_URL, SAP_CLIENT, SAP_USER and SAP_PASSWORD
SCHEME=http
[ "${SAP_USE_SSL:-false}" = "true" ] && SCHEME=https
export SAP_URL="$SCHEME://$SAP_ASHOST${SAP_PORT:+:$SAP_PORT}/"
export SAP_CLIENT SAP_USER SAP_INSECURE="${SAP_SKIP_SSL_VALIDATION:-false}"
VSP="${VSP:-vsp}"

cmd_ping() {
  command -v "$VSP" >/dev/null || die "vsp not found on PATH"
  "$VSP" search "$PACKAGE" --type DEVC
}

cmd_pull() {
  command -v "$VSP" >/dev/null || die "vsp not found on PATH"
  command -v unzip >/dev/null || die "unzip not found on PATH"
  local tmp
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' RETURN
  # export into a temp dir first, so a failed export never wipes the existing src/; vsp serializes with the abapGit
  # installed on the system (needs abapGit's developer edition and ZADT_VSP there, docs/environment.md), so the files
  # are the ones abapGit writes
  "$VSP" export "$PACKAGE" --subpackages=false -o "$tmp/pkg.zip"
  mkdir "$tmp/pkg"
  unzip -q "$tmp/pkg.zip" -d "$tmp/pkg"
  # vsp puts the package's files into a folder named after it; with FOLDER_LOGIC FULL the root package is the
  # starting folder itself
  local pkg_dir
  pkg_dir="$tmp/pkg/$SRC_DIR/$(echo "$PACKAGE" | tr '[:upper:]' '[:lower:]')"
  [ -d "$pkg_dir" ] || pkg_dir="$tmp/pkg/$SRC_DIR"
  ls "$pkg_dir"/*.xml >/dev/null 2>&1 || die "export has no files in $pkg_dir, nothing copied"
  rm -rf "$ROOT/$SRC_DIR"
  cp -r "$pkg_dir" "$ROOT/$SRC_DIR"
  echo "exported $PACKAGE into $SRC_DIR/ - review with: git status && git diff"
}

cmd_push() {
  [ -f "$ROOT/.abapgit.xml" ] && [ -d "$ROOT/$SRC_DIR" ] || die "no .abapgit.xml / $SRC_DIR/ - run pull on a system that has the code first"
  command -v python >/dev/null || die "python not found on PATH"
  # git import-zip came with vsp v2.59.0; on Windows an old `vsp` can lie next to a newer `vsp.exe`
  if ! "$VSP" git import-zip --help >/dev/null 2>&1; then
    "$VSP.exe" git import-zip --help >/dev/null 2>&1 || die "$VSP has no 'git import-zip': update vsp or set VSP"
    VSP="$VSP.exe"
  fi
  local tmp
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' RETURN
  # abapGit's offline zip: .abapgit.xml and src/, with the LF line ends abapGit writes (git's autocrlf makes them CRLF)
  python - "$tmp/pkg.zip" "$SRC_DIR" <<'EOF'
import pathlib, sys, zipfile
files = [pathlib.Path(".abapgit.xml")] + sorted(p for p in pathlib.Path(sys.argv[2]).rglob("*") if p.is_file())
with zipfile.ZipFile(sys.argv[1], "w", zipfile.ZIP_DEFLATED) as z:
    for f in files:
        data = f.read_bytes()
        z.writestr(f.as_posix(), data.replace(b"\r\n", b"\n") if f.suffix in (".abap", ".xml") else data)
print(f"{len(files)} files to import")
EOF
  # a transport request can be passed as $1 for non-local packages; vsp fails if the import was refused or had errors
  "$VSP" git import-zip "$tmp/pkg.zip" --package "$PACKAGE" --overwrite --wait 15m \
    ${1:+--transport "$1" --allow-transportable-edits}
  echo "imported $SRC_DIR/ into $PACKAGE"
}

case "${1:-}" in
  ping) cmd_ping ;;
  pull) cmd_pull ;;
  push) shift; cmd_push "$@" ;;
  *) sed -n '2,10p' "$0"; exit 1 ;;
esac
