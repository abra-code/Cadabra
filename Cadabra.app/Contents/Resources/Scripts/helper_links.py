#!/usr/bin/env python3
"""Which helper files a model loads beside its own, as the user linked them.

Usage:
  helper_links.py --store FILE get <model>                the usable links, "role TAB path" lines
  helper_links.py --store FILE list <model>               every link, "role TAB state TAB path"
  helper_links.py --store FILE set <model> <role> <file>  link <file> as the model's <role>
  helper_links.py --store FILE unset <model> <role>       remove that link
  helper_links.py --store FILE users <file>               the models linked to <file>, one a line

Some models are published without part of what they load: the per-layer lookup table (role
"table") or an MTP head ("mtp"). That part comes as a GGUF file of its own, which llama-server
adds with --shard. A link says which file a model uses for each role; gguf_info.py reads the
linked files as more parts of the model, and the launch passes them to llama-server.

A DFlash drafter (role "drafter") is a small model of its own, made for one particular model,
that drafts several tokens ahead for it to check, so it generates faster. It is linked the same
way, but llama-server loads it with --spec-draft-model, and gguf_info.py counts only its size.

The store is a JSON file:
  {"version": 1,
   "models": {"<model path>": {"real": "<its real path>",
                               "helpers": {"table": {"path": "...", "real": "...",
                                                     "bytes": N}}}}}

A model is found under the path it was linked with or under its real path: a Hugging Face
snapshot entry is a link into the repository's blobs folder, and either form can reach here.
A helper is usable ("ok") while a file of the size linked is at its path. Otherwise it is
"missing" or "changed", and the model is treated as having no link for that role, so it is
refused with the reason rather than started with the wrong file. Model Info says which.

Writes go to a temporary file renamed over the store, so a reader never sees half of one, and
"set" and "unset" hold a lock on "<store>.lock" from the read to the rename, so two windows that
write at once both keep their change. A store that cannot be read counts as empty; "set" and
"unset" then refuse rather than replace it.
"""

import contextlib
import fcntl
import json
import os
import sys
import tempfile

ROLES = ("table", "mtp", "drafter")


def load(store):
    """The store's contents; empty when there is none. ValueError when it cannot be read."""
    try:
        with open(store, "r", encoding="utf-8") as f:
            data = json.load(f)
    except FileNotFoundError:
        return {"version": 1, "models": {}}
    except (OSError, ValueError) as error:
        raise ValueError("cannot read %s: %s" % (store, error))
    if not isinstance(data, dict) or not isinstance(data.get("models"), dict):
        raise ValueError("%s is not a helper link store" % store)
    return data


@contextlib.contextmanager
def locked(store):
    """Held around a read, change and save of the store."""
    folder = os.path.dirname(store)
    if folder:
        os.makedirs(folder, exist_ok=True)
    with open(store + ".lock", "a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        yield


def save(store, data):
    # A temporary file of its own, so two writers never write into the same one.
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(store) or ".", prefix=".helper-links-")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(data, f, indent=1, sort_keys=True)
            f.write("\n")
        os.replace(tmp, store)
    except BaseException:
        with contextlib.suppress(OSError):
            os.unlink(tmp)
        raise


def entry_for(data, model):
    """(key, entry) of the model's links, by the path given or its real path; (None, None)."""
    models = data["models"]
    if model in models and isinstance(models[model], dict):
        return model, models[model]
    real = os.path.realpath(model)
    for key, entry in models.items():
        if isinstance(entry, dict) and (key == real or entry.get("real") == real):
            return key, entry
    return None, None


def helper_state(link):
    path = link.get("path") if isinstance(link, dict) else None
    if not isinstance(path, str) or not path:
        return "missing"
    try:
        size = os.stat(path).st_size
    except OSError:
        return "missing"
    return "ok" if size == link.get("bytes") else "changed"


def links_of(data, model):
    """[(role, state, path)] for the model, in ROLES order."""
    _, entry = entry_for(data, model)
    if entry is None:
        return []
    helpers = entry.get("helpers")
    if not isinstance(helpers, dict):
        return []
    found = []
    for role in ROLES:
        link = helpers.get(role)
        if isinstance(link, dict):
            found.append((role, helper_state(link), str(link.get("path", ""))))
    return found


def usable_links(store, model):
    """[(role, path)] of the model's usable helpers; none when the store cannot be read."""
    try:
        data = load(store)
    except ValueError:
        return []
    return [(role, path) for role, state, path in links_of(data, model) if state == "ok"]


def cmd_set(store, model, role, helper):
    if role not in ROLES:
        raise ValueError("unknown role %s" % role)
    if not os.path.isabs(model) or not os.path.isabs(helper):
        raise ValueError("paths must be absolute")
    size = os.stat(helper).st_size
    data = load(store)
    key, entry = entry_for(data, model)
    if entry is None:
        key, entry = model, {}
        data["models"][key] = entry
    entry["real"] = os.path.realpath(model)
    helpers = entry.get("helpers")
    if not isinstance(helpers, dict):
        helpers = {}
        entry["helpers"] = helpers
    helpers[role] = {"path": helper, "real": os.path.realpath(helper), "bytes": size}
    save(store, data)


def cmd_unset(store, model, role):
    data = load(store)
    key, entry = entry_for(data, model)
    if entry is None:
        return
    helpers = entry.get("helpers")
    if isinstance(helpers, dict):
        helpers.pop(role, None)
    if not helpers:
        del data["models"][key]
    save(store, data)


def cmd_users(store, helper):
    try:
        data = load(store)
    except ValueError:
        return []
    real = os.path.realpath(helper)
    users = []
    for key, entry in data["models"].items():
        helpers = entry.get("helpers") if isinstance(entry, dict) else None
        if not isinstance(helpers, dict):
            continue
        for link in helpers.values():
            if isinstance(link, dict) and (link.get("path") == helper or link.get("real") == real):
                users.append(key)
                break
    return users


def main(argv):
    if len(argv) < 3 or argv[0] != "--store":
        sys.stderr.write(__doc__)
        return 2
    store, command, args = argv[1], argv[2], argv[3:]
    try:
        if command in ("get", "list") and len(args) == 1:
            try:
                data = load(store)
            except ValueError:
                return 0
            for role, state, path in links_of(data, args[0]):
                if command == "list":
                    print("%s\t%s\t%s" % (role, state, path))
                elif state == "ok":
                    print("%s\t%s" % (role, path))
        elif command == "set" and len(args) == 3:
            with locked(store):
                cmd_set(store, args[0], args[1], args[2])
        elif command == "unset" and len(args) == 2:
            with locked(store):
                cmd_unset(store, args[0], args[1])
        elif command == "users" and len(args) == 1:
            for model in cmd_users(store, args[0]):
                print(model)
        else:
            sys.stderr.write(__doc__)
            return 2
    except (OSError, ValueError) as error:
        sys.stderr.write("helper_links: %s\n" % error)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
