#!/bin/bash
# Turns what lies in next/ into an update for every KriX OS PC. GitHub runs it after each push (.github/workflows/release.yml).
#   next/stable.json or next/beta.json   the new list, made by tools/publish.sh in the KriX OS source
#   next/VERSION/*.deb                   the packages of the new version, through Git LFS
#   next/krix-os-VERSION-amd64.iso.sha256   the checksum of an image. It is signed and goes to images/, so that people can check a download
# The packages become a release, because releases have no limit on downloads. Then the list is signed and put in its place.
set -euo pipefail
shopt -s nullglob
umask 077; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
[ -n "${UPDATE_KEY:-}" ] || { echo "The secret UPDATE_KEY is missing: Settings, Secrets and variables, Actions."; exit 1; }
printf '%s\n' "$UPDATE_KEY" > "$T/key.pem"
openssl pkey -in "$T/key.pem" -pubout | cmp -s - krix.pem || { echo "UPDATE_KEY doesn't belong to krix.pem, the key that the PCs know."; exit 1; }
for sum in next/*.sha256; do
    name=$(basename "$sum")
    [[ $name =~ ^krix-os-[0-9]+\.[0-9]+\.[0-9]+-amd64\.iso\.sha256$ ]] && [[ $(cat "$sum") =~ ^[0-9a-f]{64}\ \ ${name%.sha256}$ ]] || { echo "$name is not the checksum of an image"; exit 1; }
    [ ! -e "images/$name" ] || { echo "images/$name is out already. An image never changes: make the next version."; exit 1; }
    mkdir -p images; openssl pkeyutl -sign -rawin -inkey "$T/key.pem" -in "$sum" -out "$T/sig"
    openssl pkeyutl -verify -rawin -pubin -inkey krix.pem -in "$sum" -sigfile "$T/sig" > /dev/null
    git mv "$sum" "images/$name"; cp "$T/sig" "images/$name.sig"; chmod 644 "images/$name.sig"; git add "images/$name.sig"
    git commit -qm "Checksum of ${name%.sha256}"; echo "${name%.sha256} is signed"
done
for list in next/*.json; do
    name=$(basename "$list")
    case $name in stable.json|beta.json) ;; *) echo "$name is not a list"; exit 1;; esac
    python3 - "$list" "$name" <<'PY'
import hashlib, json, pathlib, sys
new = json.loads(pathlib.Path(sys.argv[1]).read_text()); old = pathlib.Path(sys.argv[2])
if old.exists() and new["serial"] <= json.loads(old.read_text())["serial"]: sys.exit("This list is not newer than the one the PCs have.")
r = new["releases"][0]; folder = pathlib.Path("next") / r["version"]
for p in r["packages"]:
    f = folder / p["url"].rsplit("/", 1)[-1]
    if f"/releases/download/v{r['version']}/" not in p["url"]: sys.exit(f"{p['url']} is not in the release v{r['version']}")
    if folder.exists() and hashlib.sha256(f.read_bytes()).hexdigest() != p["sha256"]: sys.exit(f"{f} is not the file from the list")
print(f"KriX OS {r['version']}: {len(r['packages'])} packages are right")
PY
    version=$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["releases"][0]["version"])' "$list")
    python3 -c 'import json, sys; r = json.load(open(sys.argv[1]))["releases"][0]; print("\n".join("* " + n for n in r["notes"]))' "$list" > "$T/notes"
    early=(); [ "$name" = stable.json ] || early=(--prerelease)
    if ! gh release view "v$version" > /dev/null 2>&1; then gh release create "v$version" --title "KriX OS $version" --notes-file "$T/notes" "${early[@]}" "next/$version"/*.deb
    elif [ "$name" = stable.json ]; then gh release edit "v$version" --prerelease=false --latest; fi
    openssl pkeyutl -sign -rawin -inkey "$T/key.pem" -in "$list" -out "$T/sig"
    openssl pkeyutl -verify -rawin -pubin -inkey krix.pem -in "$list" -sigfile "$T/sig" > /dev/null
    git mv -f "$list" "$name"; cp "$T/sig" "$name.sig"; chmod 644 "$name.sig"; git add "$name.sig"
    [ ! -d "next/$version" ] || git rm -rq "next/$version"
    git commit -qm "KriX OS $version, ${name%.json}"; echo "KriX OS $version is out, ${name%.json}"
done
