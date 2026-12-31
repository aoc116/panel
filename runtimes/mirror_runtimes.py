#!/usr/bin/env python3
"""Mirror verified open-source runtime archives to a GitHub Release."""
import argparse
import hashlib
import http.client
import json
import os
import re
import subprocess
import sys
import tarfile
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

TAG = "runtimes-2026.12"
MARKER = "Managed mirror of open-source runtime archives from runtimes/runtimes_latest.json."
LIMIT = 2 * 1024**3 - 1
PART_SIZE = 1900 * 1024**2
ALLOWED = {
    "php", "mysql", "mariadb", "nginx", "apache", "redis", "memcached",
    "pureftpd", "phpmyadmin", "tomcat", "openlitespeed", "tengine",
    "docker", "pm2", "nodejs", "postgresql",
}
HOSTS = {
    "museum.php.net", "www.php.net", "cdn.mysql.com", "github.com",
    "downloads.mariadb.org", "archive.mariadb.org", "nginx.org",
    "downloads.apache.org", "archive.apache.org", "download.redis.io",
    "www.memcached.org", "download.pureftpd.org", "files.phpmyadmin.net",
    "download.docker.com", "registry.npmjs.org", "nodejs.org",
    "ftp.postgresql.org",
}
META = {
    "SHA256SUMS": "All SHA-256 checksums for this manifest",
}


def log(message):
    print(message, flush=True)


def digest(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def valid_url(url):
    p = urllib.parse.urlsplit(url)
    if p.scheme != "https" or p.hostname not in HOSTS or p.username or p.password:
        raise ValueError("URL is not an approved upstream HTTPS source: " + url)
    if p.hostname == "github.com":
        if not p.path.startswith((
            "/mysql/mysql-server/", "/MariaDB/server/", "/litespeedtech/openlitespeed/",
            "/alibaba/tengine/", "/moby/moby/",
        )):
            raise ValueError("URL is not an approved upstream GitHub project: " + url)
    return url


def entries(manifest):
    result = []
    seen = set()
    for key, runtime in manifest["runtimes"].items():
        if key not in ALLOWED:
            raise ValueError("Unsupported runtime: " + key)
        for v in runtime["versions"]:
            version = str(v["version"])
            if not re.fullmatch(r"[0-9][A-Za-z0-9._-]*", version):
                raise ValueError("Invalid version: " + version)
            urls = [v["download_url"]] + list(v.get("alternative_urls", []))
            # Docker's alternative is source code, not the static binary distribution.
            if key == "docker":
                urls = [v["download_url"]]
            for url in urls:
                valid_url(url)
            suffixes = (".tar.gz", ".tgz", ".tar.xz", ".tar.bz2", ".zip")
            suffix = next((s for s in suffixes if urllib.parse.urlsplit(urls[0]).path.endswith(s)), None)
            if suffix is None:
                raise ValueError("Unsupported archive: " + urls[0])
            name = f"{key}-{version}{suffix}"
            if name in seen:
                raise ValueError("Duplicate asset: " + name)
            seen.add(name)
            result.append((key, v, name, urls, suffix))
    return result


class GitHub:
    def __init__(self):
        self.repo = os.environ["GITHUB_REPOSITORY"]
        self.token = os.environ["GH_TOKEN"]

    def request(self, method, path, body=None, missing_ok=False):
        data = None if body is None else json.dumps(body).encode()
        req = urllib.request.Request(
            "https://api.github.com/repos/" + self.repo + path,
            data=data,
            method=method,
            headers={
                "Authorization": "Bearer " + self.token,
                "Accept": "application/vnd.github+json",
                "X-GitHub-Api-Version": "2022-11-28",
                "User-Agent": "open-source-runtime-mirror",
                "Content-Type": "application/json",
            },
        )
        try:
            with urllib.request.urlopen(req, timeout=120) as r:
                content = r.read()
                return json.loads(content) if content else None
        except urllib.error.HTTPError as e:
            if missing_ok and e.code == 404:
                return None
            detail = e.read().decode("utf-8", "replace")[:1000]
            raise RuntimeError(f"GitHub {method} {path}: HTTP {e.code}: {detail}") from None

    def release(self):
        release = self.request("GET", f"/releases/tags/{TAG}", missing_ok=True)
        if release is not None:
            if MARKER not in (release.get("body") or ""):
                raise RuntimeError(f"Release {TAG} already exists and is not managed by this workflow.")
            return release
        tag = self.request("GET", f"/git/ref/tags/{TAG}", missing_ok=True)
        if tag is not None:
            raise RuntimeError(f"Tag {TAG} already exists; refusing to reuse it.")
        return self.request("POST", "/releases", {
            "tag_name": TAG,
            "target_commitish": os.environ["GITHUB_SHA"],
            "name": "Open-source runtimes 2026.12",
            "body": MARKER + "\n\nUnmodified upstream archives. Each software project retains its original license.",
            "draft": False,
            "prerelease": False,
            "make_latest": "false",
        })

    def assets(self, release_id):
        result = {}
        page = 1
        while True:
            batch = self.request("GET", f"/releases/{release_id}/assets?per_page=100&page={page}")
            for a in batch:
                result[a["name"]] = a
            if len(batch) < 100:
                return result
            page += 1

    def download_asset(self, asset, path):
        # Use gh, which handles the authenticated asset redirect without forwarding
        # credentials to a different host.
        args = [
            "gh", "api", "-H", "Accept: application/octet-stream",
            f"repos/{self.repo}/releases/assets/{asset['id']}",
        ]
        with open(path, "wb") as f:
            subprocess.run(args, stdout=f, check=True)

    def upload(self, release_id, path, name):
        size = path.stat().st_size
        if size == 0 or size > LIMIT:
            raise ValueError(f"Invalid release asset size for {name}: {size}")
        last = None
        for attempt in range(3):
            conn = http.client.HTTPSConnection("uploads.github.com", timeout=300)
            try:
                query = urllib.parse.urlencode({"name": name})
                conn.putrequest("POST", f"/repos/{self.repo}/releases/{release_id}/assets?{query}")
                conn.putheader("Authorization", "Bearer " + self.token)
                conn.putheader("Content-Type", "application/octet-stream")
                conn.putheader("Content-Length", str(size))
                conn.putheader("User-Agent", "open-source-runtime-mirror")
                conn.endheaders()
                with open(path, "rb") as f:
                    for chunk in iter(lambda: f.read(1024 * 1024), b""):
                        conn.send(chunk)
                response = conn.getresponse()
                body = response.read()
                if 200 <= response.status < 300:
                    asset = json.loads(body)
                    sha = digest(path)
                    if asset.get("size") != size or asset.get("state") != "uploaded":
                        raise RuntimeError(f"Uploaded asset verification failed: {name}")
                    if asset.get("digest") and asset["digest"] != "sha256:" + sha:
                        raise RuntimeError(f"Uploaded asset checksum mismatch: {name}")
                    return asset
                raise RuntimeError(f"Upload {name}: HTTP {response.status}: {body.decode('utf-8', 'replace')[:1000]}")
            except (OSError, http.client.HTTPException, RuntimeError) as e:
                last = e
                # Reconcile an upload whose response was lost. Never delete or replace
                # an existing asset automatically.
                try:
                    existing = self.assets(release_id).get(name)
                    if existing and existing.get("state") == "uploaded" and existing.get("size") == size:
                        if existing.get("digest") == "sha256:" + digest(path):
                            return existing
                    if existing:
                        raise RuntimeError(f"Asset {name} already exists; not overwriting it.")
                except OSError:
                    pass
                if attempt < 2:
                    time.sleep(5 * (attempt + 1))
            finally:
                conn.close()
        raise RuntimeError(f"Failed to upload {name}: {last}")


def check_asset(gh, asset, expected_sha, expected_size, tmp):
    if asset.get("state") != "uploaded" or asset.get("size") != expected_size:
        raise RuntimeError(f"Existing asset {asset['name']} does not match; leaving it unchanged.")
    actual = asset.get("digest")
    if actual:
        actual = actual.removeprefix("sha256:")
    else:
        p = tmp / "verify-download"
        gh.download_asset(asset, p)
        actual = digest(p)
        p.unlink()
    if actual != expected_sha:
        raise RuntimeError(f"Existing asset {asset['name']} has a different checksum; leaving it unchanged.")


def put_immutable(gh, release_id, assets, path, name, tmp):
    sha = digest(path)
    size = path.stat().st_size
    if name in assets:
        check_asset(gh, assets[name], sha, size, tmp)
    else:
        assets[name] = gh.upload(release_id, path, name)
    return sha


def download(v, urls, suffix, tmp):
    errors = []
    for url in urls:
        path = tmp / "download"
        try:
            log("Downloading " + url)
            req = urllib.request.Request(url, headers={
                "User-Agent": "Mozilla/5.0 open-source-runtime-mirror",
                "Accept-Encoding": "identity",
            })
            with urllib.request.urlopen(req, timeout=120) as r, open(path, "wb") as f:
                if urllib.parse.urlsplit(r.geturl()).scheme != "https":
                    raise RuntimeError("Refusing a non-HTTPS redirect")
                length = r.headers.get("Content-Length")
                size = 0
                for chunk in iter(lambda: r.read(1024 * 1024), b""):
                    f.write(chunk)
                    size += len(chunk)
            if size == 0:
                raise RuntimeError("Empty download")
            if length is not None and int(length) != size:
                raise RuntimeError(f"Truncated download: {size} != {length}")
            expected = v.get("download_check", {}).get("size")
            if url == urls[0] and expected and size != expected:
                # GitHub-generated archives may change compression while retaining content.
                if urllib.parse.urlsplit(url).hostname != "github.com":
                    raise RuntimeError(f"Size differs from manifest: {size} != {expected}")
            sha = digest(path)
            if v.get("sha256") and sha.lower() != v["sha256"].lower():
                raise RuntimeError("SHA-256 differs from upstream manifest checksum")
            if suffix == ".zip":
                import zipfile
                with zipfile.ZipFile(path) as z:
                    if z.testzip() is not None:
                        raise RuntimeError("Corrupt ZIP archive")
            else:
                # Read through the entire compressed stream to detect truncation.
                import lzma
                import bz2
                import gzip
                opener = {".tar.xz": lzma.open, ".tar.bz2": bz2.open}.get(suffix, gzip.open)
                with opener(path, "rb") as f:
                    while f.read(1024 * 1024):
                        pass
                with tarfile.open(path, "r:*") as t:
                    if t.next() is None:
                        raise RuntimeError("Empty TAR archive")
            return path, sha, size, url
        except Exception as e:
            errors.append(f"{url}: {e}")
            log(f"Download failed: {url}: {e}")
            if path.exists():
                path.unlink()
    raise RuntimeError("; ".join(errors))


def metadata_path(name):
    return name + ".mirror.json"


def mirror_one(gh, release_id, assets, entry, tmp):
    key, v, name, urls, suffix = entry
    record_name = metadata_path(name)
    if record_name in assets:
        p = tmp / record_name
        gh.download_asset(assets[record_name], p)
        record = json.loads(p.read_text())
        if record["runtime"] != key or record["version"] != str(v["version"]) or record["archive"] != name:
            raise RuntimeError("Existing metadata does not match " + name)
        if record["download_url"] not in urls:
            raise RuntimeError("Upstream URL changed for existing asset " + name)
        if v.get("sha256") and record["sha256"] != v["sha256"]:
            raise RuntimeError("Manifest checksum changed for existing asset " + name)
        for part in record["assets"]:
            if part["name"] not in assets:
                raise RuntimeError("Missing previously recorded asset: " + part["name"])
            check_asset(gh, assets[part["name"]], part["sha256"], part["size"], tmp)
        log("Already mirrored: " + name)
        return record

    path, sha, size, url = download(v, urls, suffix, tmp)
    parts = []
    if size <= LIMIT:
        parts.append((path, name))
    else:
        with open(path, "rb") as f:
            index = 1
            while True:
                part = tmp / f"{name}.part{index:03d}"
                remaining = PART_SIZE
                with open(part, "wb") as out:
                    while remaining:
                        chunk = f.read(min(1024 * 1024, remaining))
                        if not chunk:
                            break
                        out.write(chunk)
                        remaining -= len(chunk)
                if part.stat().st_size == 0:
                    part.unlink()
                    break
                parts.append((part, part.name))
                index += 1

    record = {
        "runtime": key,
        "version": str(v["version"]),
        "archive": name,
        "download_url": url,
        "sha256": sha,
        "size": size,
        "upstream_checksum_verified": bool(v.get("sha256")),
        "assets": [],
    }
    for part, part_name in parts:
        part_sha = put_immutable(gh, release_id, assets, part, part_name, tmp)
        record["assets"].append({
            "name": part_name,
            "sha256": part_sha,
            "size": part.stat().st_size,
        })
    p = tmp / record_name
    p.write_text(json.dumps(record, indent=2, ensure_ascii=False) + "\n")
    put_immutable(gh, release_id, assets, p, record_name, tmp)
    log("Mirrored: " + name)
    return record


def update_checksums(gh, release_id, assets, records, tmp):
    if not records:
        return
    lines = []
    for record in records:
        for part in record["assets"]:
            lines.append(f"{part['sha256']}  {part['name']}\n")
    content = "".join(sorted(lines, key=lambda s: s.split("  ", 1)[1]))
    p = tmp / "SHA256SUMS"
    p.write_text(content)
    existing = assets.get("SHA256SUMS")
    if existing:
        sha = digest(p)
        if existing.get("digest") == "sha256:" + sha:
            return
        old = tmp / "old-SHA256SUMS"
        gh.download_asset(existing, old)
        previous = old.read_text()
        if previous == content:
            return
        # Checksum list is generated by this managed workflow. Require that the
        # new list preserves every previously recorded checksum.
        if not set(previous.splitlines()).issubset(set(content.splitlines())):
            raise RuntimeError("Existing SHA256SUMS conflicts with generated checksums; leaving it unchanged.")
        # Preserve the old checksum file under a content-addressed name before
        # updating the generated index, so a failed upload does not lose it.
        backup = "SHA256SUMS-" + digest(old)[:16]
        put_immutable(gh, release_id, assets, old, backup, tmp)
        gh.request("DELETE", f"/releases/assets/{existing['id']}")
        del assets["SHA256SUMS"]
    assets["SHA256SUMS"] = gh.upload(release_id, p, "SHA256SUMS")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--manifest", default="runtimes/runtimes_latest.json")
    parser.add_argument("--runtime", default="all")
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    manifest = json.loads(Path(args.manifest).read_text())
    all_entries = entries(manifest)
    if args.runtime != "all" and args.runtime not in manifest["runtimes"]:
        parser.error("unknown runtime: " + args.runtime)
    selected = [e for e in all_entries if args.runtime in ("all", e[0])]
    log(f"Manifest contains {len(all_entries)} archives; selected {len(selected)}.")
    if args.check:
        return 0

    gh = GitHub()
    release = gh.release()
    rid = release["id"]
    assets = gh.assets(rid)
    failures = []
    # Small archives first, so more useful files are available early.
    selected.sort(key=lambda e: e[1].get("download_check", {}).get("size") or 0)
    for entry in selected:
        try:
            with tempfile.TemporaryDirectory() as d:
                mirror_one(gh, rid, assets, entry, Path(d))
        except Exception as e:
            failures.append(f"{entry[2]}: {e}")
            log(f"ERROR {entry[2]}: {e}")

    records = []
    with tempfile.TemporaryDirectory() as d:
        tmp = Path(d)
        assets = gh.assets(rid)
        for key, v, name, urls, suffix in all_entries:
            record_name = metadata_path(name)
            if record_name in assets:
                p = tmp / record_name
                gh.download_asset(assets[record_name], p)
                records.append(json.loads(p.read_text()))
        update_checksums(gh, rid, assets, records, tmp)

    summary = (
        f"Release: {release['html_url']}\n\n"
        f"Mirrored archives: {len(records)} / {len(all_entries)}\n\n"
        f"Failures in this run: {len(failures)}\n"
    )
    log(summary)
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as f:
            f.write(summary)
            for failure in failures:
                f.write("\n- " + failure.replace("\n", " ") + "\n")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
