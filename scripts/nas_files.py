# Runs on the NAS as root (via nas_py in lib.sh). The data folder is owned by
# the agent (UID 568), so everything in it is treated as hostile: no symlinks,
# hardlinks, FIFOs or oversized files are followed or read, and writes go
# through mkstemp + fchmod/fchown + rename.
#
# Request: one JSON object on stdin with "cmd" and its fields.
# Response: JSON on stdout. Exit 0 ok, 1 usage/setup error, 6 unsafe file.
import json, os, stat, sys, tempfile

import yaml

UID = GID = 568
MAX_BYTES = 1 << 20


class Unsafe(Exception):
    pass


def fail(code, msg):
    print(msg, file=sys.stderr)
    sys.exit(code)


def safe_read(path):
    """Return the file's text, None if missing. Raise Unsafe for anything but a
    small, single-linked regular file."""
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except FileNotFoundError:
        return None
    except OSError:
        raise Unsafe(f"{path} is a symlink or cannot be opened safely")
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            raise Unsafe(f"{path} is not a regular file")
        if st.st_nlink != 1:
            raise Unsafe(f"{path} has {st.st_nlink} hard links")
        if st.st_size > MAX_BYTES:
            raise Unsafe(f"{path} is larger than {MAX_BYTES} bytes")
        chunks, total = [], 0
        while total <= MAX_BYTES:
            b = os.read(fd, 65536)
            if not b:
                break
            chunks.append(b)
            total += len(b)
        return b"".join(chunks).decode("utf-8", "replace")
    finally:
        os.close(fd)


def safe_write(path, text, mode, uid=UID, gid=GID):
    """Atomically replace path (replacing a link rather than following it)."""
    d, name = os.path.split(path)
    fd, tmp = tempfile.mkstemp(dir=d, prefix=f".{name}.")
    try:
        with os.fdopen(fd, "w") as f:
            f.write(text)
            f.flush()
            os.fchmod(f.fileno(), mode)
            os.fchown(f.fileno(), uid, gid)
            os.fsync(f.fileno())
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except FileNotFoundError:
            pass
        raise


def require_dir(path):
    try:
        st = os.lstat(path)
    except FileNotFoundError:
        fail(1, f"{path} does not exist yet; run ./deploy.sh first")
    if not stat.S_ISDIR(st.st_mode):
        raise Unsafe(f"{path} is not a directory")


def leaves(d, prefix=""):
    """Flatten nested dicts to {"a.b": value}."""
    out = {}
    for k, v in (d or {}).items():
        key = f"{prefix}{k}"
        if isinstance(v, dict) and v:
            out.update(leaves(v, key + "."))
        else:
            out[key] = v
    return out


def get(d, dotted):
    cur = d
    for part in dotted.split("."):
        if not isinstance(cur, dict) or part not in cur:
            return "(missing)"
        cur = cur[part]
    return cur


def config_status(req):
    """Compare the NAS config against the last deployed copy, key by key, for
    the keys this repo manages. Keys Hermes adds itself are ignored."""
    require_dir(req["data_dir"])
    nas_text = safe_read(os.path.join(req["data_dir"], "config.yaml"))
    last_text = safe_read(req["last_deployed"])
    repo_text = req["repo_config"]
    baseline = yaml.safe_load(last_text if last_text is not None else repo_text)
    drift = []
    if nas_text is not None:
        try:
            nas = yaml.safe_load(nas_text) or {}
            if not isinstance(nas, dict):
                raise ValueError
        except Exception:
            nas = None
            drift.append(["config.yaml", "(not valid YAML)", "(valid YAML)"])
        if nas is not None:
            for key, want in leaves(baseline).items():
                have = get(nas, key)
                if have != want:
                    drift.append([key, have, want])
    return {
        "nas_exists": nas_text is not None,
        "drift": drift,
        "needs_push": nas_text is None or bool(drift) or last_text != repo_text,
    }


def config_push(req):
    require_dir(req["data_dir"])
    safe_write(os.path.join(req["data_dir"], "config.yaml"), req["repo_config"], 0o640)
    safe_write(req["last_deployed"], req["repo_config"], 0o600, 0, 0)
    legacy = os.path.join(os.path.dirname(req["last_deployed"]), ".deployed-config.sha256")
    if os.path.lexists(legacy):
        os.unlink(legacy)
    return {"ok": True}


def parse_env(text):
    names = {}
    for line in (text or "").splitlines():
        if "=" in line and not line.lstrip().startswith("#"):
            k, v = line.split("=", 1)
            names[k.strip()] = v
    return names


def env_check(req):
    path = req["env_path"]
    require_dir(os.path.dirname(path))
    text = safe_read(path)
    if text is None:
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        os.fchown(fd, UID, GID)
        os.close(fd)
        text = ""
    env = parse_env(text)
    return {"missing": [n for n in req["required"] if not env.get(n)]}


def env_set(req):
    path, name, value = req["env_path"], req["name"], req["value"]
    if name not in req["allowed"] or "\n" in value or not value:
        fail(1, "bad name or value")
    require_dir(os.path.dirname(path))
    lines = (safe_read(path) or "").splitlines()
    out, done = [], False
    for line in lines:
        if line.startswith(name + "="):
            if not done:
                out.append(f"{name}={value}")
                done = True
            continue
        out.append(line)
    if not done:
        out.append(f"{name}={value}")
    safe_write(path, "\n".join(out) + "\n", 0o600)
    return {"ok": True}


OK_STATES = {"connected"}
PENDING_STATES = {"connecting", "starting", "retrying", "reconnecting", None}


def platform_status(req):
    """Read Hermes's gateway_state.json and decide whether every chat platform
    connected after `since` (UTC ISO time the deploy started).
    verdict: ok | wait (not settled yet) | fail (detail says why)."""
    from datetime import datetime

    text = safe_read(os.path.join(req["data_dir"], "gateway_state.json"))
    if text is None:
        return {"verdict": "wait", "detail": "no gateway state yet"}
    try:
        state = json.loads(text)
        updated = datetime.fromisoformat(state["updated_at"])
    except Exception:
        return {"verdict": "wait", "detail": "gateway state unreadable"}
    if updated < datetime.fromisoformat(req["since"]):
        return {"verdict": "wait", "detail": "gateway state is from before this deploy"}
    platforms = {k: v for k, v in (state.get("platforms") or {}).items() if k != "api_server"}
    failed = [
        f"{name}: {p.get('state')} - {p.get('error_message') or 'no error message'}"
        for name, p in platforms.items()
        if p.get("state") not in OK_STATES | PENDING_STATES or p.get("needs_attention")
    ]
    if failed:
        return {"verdict": "fail", "detail": "; ".join(failed)}
    if not platforms or any(p.get("state") in PENDING_STATES for p in platforms.values()):
        return {"verdict": "wait", "detail": "platforms still connecting"}
    return {"verdict": "ok", "detail": ", ".join(f"{n} connected" for n in platforms)}


def main():
    req = json.load(sys.stdin)
    handler = {
        "config-status": config_status,
        "config-push": config_push,
        "env-check": env_check,
        "env-set": env_set,
        "platform-status": platform_status,
    }.get(req.get("cmd"))
    if handler is None:
        fail(1, f"unknown cmd {req.get('cmd')!r}")
    try:
        print(json.dumps(handler(req), default=str))
    except Unsafe as e:
        fail(6, f"refusing: {e}. Inspect it on the NAS before deploying.")


main()
