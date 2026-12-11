#!/usr/bin/env python3
import hashlib
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request

REPO = "ksiloret44-afk/MacVise-Releases"
TOKEN_FILE = "/Users/kevin/.gemini/antigravity/scratch/cache/.macvise_gh_token"


def sha256_file(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def gh_request(url, token, method="GET", data=None, content_type="application/json"):
    headers = {
        "Authorization": f"Bearer {token}",
        "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
        "User-Agent": "MacVise-Release-Publisher",
    }
    if data is not None:
        headers["Content-Type"] = content_type
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    with urllib.request.urlopen(req, timeout=120) as resp:
        return json.loads(resp.read().decode("utf-8"))


def main():
    if len(sys.argv) < 2:
        print("Usage: publish_release.py <version> [notes]")
        sys.exit(1)

    version = sys.argv[1].lstrip("v")
    tag = f"v{version}"
    notes = sys.argv[2] if len(sys.argv) > 2 else (
        f"MacVise v{version} (Universel — Intel & Apple Silicon, macOS 13+)\n"
        "- Mises à jour automatiques intégrées au lancement\n"
        "- Correction du double-clic SFTP sur Mac Intel / macOS 13 Ventura\n"
        "- Thèmes applicables à toute l'interface"
    )

    with open(TOKEN_FILE, "r", encoding="utf-8") as f:
        token = f.read().strip()

    root = os.path.dirname(os.path.abspath(__file__))
    rel_dir = os.path.join(root, "releases", tag)
    zip_path = os.path.join(rel_dir, "MacVise-Universal.zip")
    dmg_path = os.path.join(rel_dir, f"MacVise-{version}-Universal.dmg")

    for p in (zip_path, dmg_path):
        if not os.path.exists(p):
            print(f"❌ Fichier introuvable : {p}")
            sys.exit(1)

    zip_sha = sha256_file(zip_path)
    body = f"{notes}\n\nSHA256: {zip_sha}"

    # 1. Vérifier si la release existe déjà, sinon la créer
    release = None
    try:
        release = gh_request(f"https://api.github.com/repos/{REPO}/releases/tags/{tag}", token)
        print(f"ℹ️ Release {tag} existante trouvée (id={release['id']}), mise à jour…")
        payload = json.dumps({"name": f"MacVise {version}", "body": body}).encode("utf-8")
        release = gh_request(f"https://api.github.com/repos/{REPO}/releases/{release['id']}", token, method="PATCH", data=payload)
    except urllib.error.HTTPError as e:
        if e.code == 404:
            payload = json.dumps({
                "tag_name": tag,
                "name": f"MacVise {version}",
                "body": body,
                "draft": False,
                "prerelease": False,
            }).encode("utf-8")
            release = gh_request(f"https://api.github.com/repos/{REPO}/releases", token, method="POST", data=payload)
            print(f"✅ Release {tag} créée (id={release['id']})")
        else:
            print(f"❌ Erreur GitHub API ({e.code}): {e.read().decode('utf-8', errors='ignore')}")
            sys.exit(1)

    # 2. Supprimer d'anciens assets de même nom s'il y en a
    existing_assets = {a["name"]: a["id"] for a in release.get("assets", [])}
    upload_base = release["upload_url"].split("{")[0]

    for file_path, mime in [
        (zip_path, "application/zip"),
        (dmg_path, "application/octet-stream"),
    ]:
        fname = os.path.basename(file_path)
        if fname in existing_assets:
            aid = existing_assets[fname]
            del_req = urllib.request.Request(
                f"https://api.github.com/repos/{REPO}/releases/assets/{aid}",
                headers={
                    "Authorization": f"Bearer {token}",
                    "Accept": "application/vnd.github+json",
                    "User-Agent": "MacVise-Release-Publisher",
                },
                method="DELETE",
            )
            urllib.request.urlopen(del_req, timeout=30).read()
            print(f"♻️ Ancien asset {fname} remplacé")

        with open(file_path, "rb") as f:
            raw = f.read()
        up_url = f"{upload_base}?name={urllib.parse.quote(fname)}"
        print(f"⬆️ Upload de {fname} ({len(raw) / 1048576:.1f} Mo)…")
        gh_request(up_url, token, method="POST", data=raw, content_type=mime)
        print(f"✅ {fname} uploadé !")

    print(f"\n🎉 RELEASE PUBLIÉE : {release['html_url']}")
    print(f"🔒 SHA256 (ZIP)    : {zip_sha}")

    # 3. Annonce automatique sur le serveur Discord MacVise (#annonces)
    wh_path = "/Users/kevin/.gemini/antigravity/scratch/cache/.macvise_discord_webhook"
    if os.path.exists(wh_path):
        wh_url = open(wh_path).read().strip()
        if wh_url.startswith("https://discord.com/api/webhooks/"):
            clean_notes = notes.replace("\\n", "\n")[:1800]
            embed = {
                "username": "MacVise Releases",
                "embeds": [{
                    "title": f"Nouvelle mise à jour — MacVise macOS {tag}",
                    "description": clean_notes,
                    "url": release["html_url"],
                    "color": 0x4F8CFF,
                    "fields": [
                        {"name": "Téléchargement", "value": "[macvise.fr](https://macvise.fr) · [GitHub Release](" + release["html_url"] + ")", "inline": False}
                    ],
                    "footer": {"text": "MacVise · macOS Universal (Apple Silicon & Intel)"}
                }]
            }
            try:
                dreq = urllib.request.Request(
                    wh_url,
                    data=json.dumps(embed).encode("utf-8"),
                    method="POST",
                    headers={"Content-Type": "application/json", "User-Agent": "MacVise-Release-Publisher"}
                )
                urllib.request.urlopen(dreq, timeout=15).read()
                print("📣 Annonce publiée automatiquement sur Discord (#annonces) !")
            except Exception as de:
                print(f"⚠️ Webhook Discord ignoré : {de}")


if __name__ == "__main__":
    main()
