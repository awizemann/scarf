#!/usr/bin/env python3
"""Diff Scarf's hand-mirrored Hermes provider tables against hermes_cli source.

Scarf mirrors provider tables out of hermes_cli by hand; this script
turns the "reconcile on every Hermes bump" chore into a mechanical gate:

  1. ModelCatalogService.providerAliases   <->  ALIASES
     (identity entries like "lmstudio": "lmstudio" are skipped on the Hermes
     side — Scarf deliberately omits them)
  2. ModelPreflight.aggregatorProviders    <->  HERMES_OVERLAYS entries with
     is_aggregator=True, UNION hermes_cli/model_normalize.py
     _AGGREGATOR_PROVIDERS ("Providers whose APIs consume vendor/model
     slugs") canonicalised through ALIASES. The second source is the one
     that names `nous`, which providers.py does not mark is_aggregator —
     mirroring providers.py alone is how Nous users got a false mismatch
     banner (S06-F1). An absent model_normalize.py (pre-v2026.4.8) SKIPs;
     a present one whose set can't be parsed exits.
  3. ModelCatalogService.overlayOnlyProviders keys
                                           <->  HERMES_OVERLAYS keys that are
     absent from the models.dev cache (~/.hermes/models_dev_cache.json).
     "Missing from Scarf" fails (the picker can't reach that provider);
     "in Scarf but now also in models.dev" only warns (the catalog entry wins
     in loadProviders(), the overlay is dormant fallback); an entry that is
     neither a Hermes overlay nor a bundled plugin provider (lane 4's subject,
     which overlayOnlyProviders deliberately mirrors) fails as a stale
     provider. The lane cannot run without the cache file (fresh machine);
     that is a SKIP, and a skip is non-OK unless --allow-skip is passed.
  5. ModelCatalogService.capabilityProviderOverrides (+ providerAliases)
                                           <->  agent/models_dev.py
     PROVIDER_TO_MODELS_DEV. This is the SECOND provider table and it answers
     a different question from ALIASES: which models.dev catalog a provider's
     capability metadata lives in. The lane emulates Swift's
     `modelsDevProviderKey` (overrides, then providers.py-alias resolution,
     then overrides again) and FAILs on any Hermes entry Scarf resolves
     differently — that is how `meta-ai` -> `meta` and `opencode-free` ->
     `opencode` were silently missing. A Scarf override Hermes has no entry
     for only WARNs: `openai-api` used to be exactly that, a deliberate Scarf
     extension.
  4. Plugin-registered providers (plugins/model-providers/<name>/__init__.py)
     that hermes_cli/models_catalog_static.py:356-367 auto-appends to
     CANONICAL_PROVIDERS  <->  Scarf's reachable provider set (models.dev cache
     keys + overlayOnlyProviders + LocalModelProviders). WARNs — never FAILs —
     for a provider Scarf can't reach: these are bundled plugins, so the roster
     moves independently of providers.py and a hard gate here would block a
     release on someone else's plugin drop. A plugin name that is already a
     static CANONICAL_PROVIDERS slug is skipped (Hermes does not auto-append
     it), and reachability resolves through BOTH alias tables in either
     direction.
  6. HermesProviderCredentials.providerEnvVars  <->  the env vars Hermes'
     `_has_any_provider_configured` (hermes_cli/main.py) counts: its literal
     `provider_env_vars` set, plus the `api_key_env_vars` of every `api_key`
     row in hermes_cli/auth.py `_REGISTRY_ROWS`, plus what
     `register_plugin_provider` (hermes_cli/auth_plugin_providers.py) mirrors
     in from bundled plugins: api_key profiles whose name is neither a
     built-in row nor in `_REGISTRY_PLUGIN_SKIP`, with `*_URL` vars dropped.
     This is the chat's "No AI provider credentials" hint (S15-F4). FAILs
     both ways; a table whose shape changed exits; a plugin registration it
     can't read statically is a WARN, like lane 4.
  7. OptionalMCPCatalog.entries  <->  optional-mcps/*/manifest.yaml. Scarf's
     "Browse Catalog…" roster is a hand-copied snapshot of Hermes's catalog;
     every entry's name, description, transport type and url, auth type,
     install-time `auth.env` names (Scarf's `installPrompts`) and
     `tools.default_enabled`/`default_excluded` must match its manifest,
     and the two name sets must be equal. FAILs both ways (a missing entry
     hides a catalog server; a stale one offers an install that fails —
     T4-F1: asana's retired endpoint, n8n's retired bridge). The manifests
     are read with a small YAML-subset reader (no PyYAML dependency); a
     manifest it can't read is a hard error, not a skip. From v1.0.0 Hermes
     has no catalog: a tag whose dashboard carries the removal tombstone and
     whose `hermes mcp` has no `catalog`/`install` is a checked REMOVED
     result (either verb back without manifests FAILs); a tag with neither
     manifests nor tombstone is pre-catalog and SKIPs.
  8. HermesRoutableProviders.providerIDs  <->  every `model.provider` name
     Hermes's runtime resolver accepts: `_REGISTRY_ROWS` ids plus the plugin
     rows and aliases `sync_plugin_provider_registry` mirrors in, every
     `_plugin_aliases()` key (auth.py `_PROVIDER_ALIASES`, then plugin
     aliases) that lands on one of those or on openrouter/custom, and the
     name-only runtime shortcuts (`auto`, `moa`, `_VERTEX_NAMES`,
     `_DIRECT_API_BASE_URLS`). Scarf's model picker hides every other
     models.dev provider and preflight warns on one (S06-F1). FAILs both
     ways. Checked once against Hermes's own `is_runtime_provider_routable`
     at v2026.9.24: identical (194 names).

Usage:
    scripts/check-hermes-tables.py [path/to/hermes-agent]
                                   [--tag <tag> | --worktree] [--allow-skip]

The Hermes checkout defaults to $HERMES_SRC, then ~/.hermes/hermes-agent.

READ MODE. By default every Hermes file is read AT A TAG via
``git -C <checkout> show <tag>:<path>`` — never from the checkout's working
tree, which is whatever the last person left checked out (a reviewer's
`v2026.9.7-385-g9e6c4100cb` tree printed OK and meant nothing). The tag
defaults to ``HERMES_TARGET_TAG`` below, the ONE place this repo records the
tag Scarf targets; ``--tag`` overrides it and ``--worktree`` opts back into
reading the working tree for local development. The checkout is only ever
READ — no command here writes to it or moves its HEAD. The mode is printed in
the verdict line.

FAIL CLOSED. A lane that cannot run does NOT leave the verdict at OK: every
skip prints ``SKIPPED lane N`` and exits non-zero unless ``--allow-skip`` is
passed. A Hermes table that is present but not the shape a lane parses is a
hard error, not a skip — that is how a table rename would otherwise slip
through as a silent pass.

Exits 1 on any FAIL, 2 on a SKIPPED lane without --allow-skip, 0 on PASS/WARN.
"""

import argparse
import ast
import json
import os
import re
import subprocess
import sys

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CATALOG_SWIFT = os.path.join(
    REPO, "scarf/Packages/ScarfCore/Sources/ScarfCore/Services/ModelCatalogService.swift")
PREFLIGHT_SWIFT = os.path.join(
    REPO, "scarf/Packages/ScarfCore/Sources/ScarfCore/Services/ModelPreflight.swift")
CREDENTIALS_SWIFT = os.path.join(
    REPO, "scarf/Packages/ScarfCore/Sources/ScarfCore/Services/HermesProviderCredentials.swift")
LOCAL_PROVIDERS_SWIFT = os.path.join(
    REPO, "scarf/Packages/ScarfCore/Sources/ScarfCore/Services/LocalModelProviders.swift")
ROUTABLE_SWIFT = os.path.join(
    REPO, "scarf/Packages/ScarfCore/Sources/ScarfCore/Services/HermesRoutableProviders.swift")
MCP_CATALOG_SWIFT = os.path.join(
    REPO, "scarf/Packages/ScarfCore/Sources/ScarfCore/Models/OptionalMCPCatalog.swift")
OPTIONAL_MCPS_DIR = "optional-mcps"
DEFAULT_HERMES = os.environ.get(
    "HERMES_SRC", os.path.expanduser("~/.hermes/hermes-agent"))
MODELS_DEV_CACHE = os.path.expanduser("~/.hermes/models_dev_cache.json")

# The ONE place this repo records the Hermes tag Scarf targets, and the default
# `--tag`. Bump it in the same commit that bumps a capability floor in
# HermesCapabilities.swift; the audit trail for what the tag means lives in the
# `// MARK: vX.Y (<tag>) flags` sections there, not here.
HERMES_TARGET_TAG = "v1.0.0"

failures = []
warnings = []
skipped = []


class HermesSource:
    """Reads Hermes files either at a git tag or from the checkout's work tree.

    Every lane goes through this instead of `open()` so the read mode is a
    single decision made once, in one place, and cannot be mode-correct in one
    lane and working-tree in another.
    """

    def __init__(self, checkout, tag=None):
        self.checkout = checkout
        self.tag = tag  # None => working tree

    @property
    def mode(self):
        return f"tag {self.tag}" if self.tag else f"WORKING TREE of {self.checkout}"

    def _git(self, *args):
        try:
            proc = subprocess.run(["git", "-C", self.checkout, *args],
                                  capture_output=True, text=True, timeout=30)
        except (OSError, subprocess.SubprocessError) as exc:
            sys.exit(f"error: git {' '.join(args)} failed in {self.checkout}: {exc}")
        return proc

    def read(self, relpath):
        """File contents, or None when the path doesn't exist at this revision."""
        if self.tag is None:
            full = os.path.join(self.checkout, relpath)
            if not os.path.exists(full):
                return None
            with open(full) as fh:
                return fh.read()
        proc = self._git("show", f"{self.tag}:{relpath}")
        return proc.stdout if proc.returncode == 0 else None

    def listdir(self, relpath):
        """Sorted entry names directly under `relpath`, or [] when it is absent."""
        if self.tag is None:
            full = os.path.join(self.checkout, relpath)
            if not os.path.isdir(full):
                return []
            return sorted(os.listdir(full))
        proc = self._git("ls-tree", "--name-only", f"{self.tag}:{relpath}")
        if proc.returncode != 0:
            return []
        return sorted(line.rstrip("/") for line in proc.stdout.splitlines() if line)

    def describe(self):
        """`git describe` of whatever is checked out, or None."""
        proc = self._git("describe", "--tags", "--always", "--dirty")
        return proc.stdout.strip() if proc.returncode == 0 else None

    def validate(self):
        """Fail fast on a checkout/tag that can't answer — never read a blank."""
        if not os.path.isdir(self.checkout):
            sys.exit(f"error: {self.checkout} is not a directory — pass the "
                     f"hermes-agent checkout path")
        if self.tag is None:
            return
        if self._git("rev-parse", "--verify", f"{self.tag}^{{commit}}").returncode != 0:
            sys.exit(f"error: tag '{self.tag}' does not exist in {self.checkout} "
                     f"— fetch it, or pass --worktree to read the working tree")


PROVIDERS_PY = "hermes_cli/providers.py"


def parse_hermes(src):
    """AST-walk providers.py for ALIASES and HERMES_OVERLAYS.

    ``ALIASES`` has had two shapes. Through v0.21.0 it was a dict literal
    ``{alias: canonical}``. At v0.21.1 (`hermes_cli/providers.py:117,139`) it
    became a dict COMPREHENSION inverting a new ``_ALIAS_GROUPS``
    ``{canonical: (alias, ...)}`` literal — walking `.keys`/`.values` on an
    `ast.DictComp` raises AttributeError. Both shapes are handled; the literal
    path stays so the script keeps working against older tags.
    """
    text = src.read(PROVIDERS_PY)
    if text is None:
        sys.exit(f"error: {PROVIDERS_PY} not found at {src.mode} — pass the "
                 f"hermes-agent checkout path")
    tree = ast.parse(text)
    aliases, alias_groups, overlay_keys, aggregators = {}, {}, [], set()
    aliases_shape = None
    for node in ast.walk(tree):
        if not isinstance(node, ast.AnnAssign):
            continue
        name = getattr(node.target, "id", "")
        if name == "_ALIAS_GROUPS":
            # {canonical: (alias, ...)} — invert exactly as Hermes does.
            for k, v in zip(node.value.keys, node.value.values):
                if not isinstance(v, (ast.Tuple, ast.List)):
                    continue
                for elt in v.elts:
                    if isinstance(elt, ast.Constant):
                        alias_groups[elt.value] = k.value
        elif name == "ALIASES":
            if isinstance(node.value, ast.Dict):
                aliases_shape = "dict"
                for k, v in zip(node.value.keys, node.value.values):
                    aliases[k.value] = v.value
            elif isinstance(node.value, ast.DictComp):
                # The v0.21.1+ inversion of `_ALIAS_GROUPS` — filled in below
                # (declaration order is not guaranteed here).
                aliases_shape = "comprehension"
            else:
                # A THIRD shape (a `dict(...)` call, a module-level merge, a
                # name alias). Falling through here used to leave `aliases`
                # empty and let the `alias_groups` fallback below quietly
                # substitute a DIFFERENT table's contents — the same
                # silent-substitute hole lane 5 was hardened against in P27.
                aliases_shape = "unknown"
        elif name == "HERMES_OVERLAYS":
            for k, v in zip(node.value.keys, node.value.values):
                overlay_keys.append(k.value)
                if isinstance(v, ast.Call):
                    for kw in v.keywords:
                        if (kw.arg == "is_aggregator"
                                and isinstance(kw.value, ast.Constant)
                                and kw.value.value is True):
                            aggregators.add(k.value)
    if aliases_shape == "unknown":
        sys.exit(f"error: ALIASES in {PROVIDERS_PY} at {src.mode} is neither a "
                 f"dict literal nor the _ALIAS_GROUPS comprehension — its shape "
                 f"changed and this script must be updated, not guessed past")
    if aliases_shape == "comprehension":
        # ONLY the comprehension shape may be answered from `_ALIAS_GROUPS`.
        aliases = alias_groups
    if not aliases or not overlay_keys:
        sys.exit(f"error: could not parse ALIASES/HERMES_OVERLAYS from "
                 f"{PROVIDERS_PY} at {src.mode}")
    return aliases, overlay_keys, aggregators


MODEL_NORMALIZE_PY = "hermes_cli/model_normalize.py"


def parse_normalize_aggregators(src):
    """``_AGGREGATOR_PROVIDERS`` from hermes_cli/model_normalize.py — a
    ``frozenset({...})`` literal (`:30-32` at v2026.9.24; `:60-65` at
    v2026.4.8, where the file first appears).

    Returns ``None`` when the file does not exist at this read (an older
    Hermes: a SKIP, not a pass). FAILS CLOSED like `parse_hermes`: a file
    that exists but whose set is renamed, reshaped or non-literal exits
    rather than quietly checking against an empty set.
    """
    text = src.read(MODEL_NORMALIZE_PY)
    if text is None:
        return None
    for node in ast.walk(ast.parse(text)):
        if isinstance(node, ast.AnnAssign):
            name, value = getattr(node.target, "id", ""), node.value
        elif isinstance(node, ast.Assign) and len(node.targets) == 1:
            name, value = getattr(node.targets[0], "id", ""), node.value
        else:
            continue
        if name != "_AGGREGATOR_PROVIDERS":
            continue
        # frozenset({...}) / frozenset([...]) / a bare set literal.
        if (isinstance(value, ast.Call) and getattr(value.func, "id", "") == "frozenset"
                and len(value.args) == 1):
            value = value.args[0]
        if isinstance(value, (ast.Set, ast.List, ast.Tuple)) and value.elts and all(
                isinstance(e, ast.Constant) and isinstance(e.value, str) for e in value.elts):
            return {e.value for e in value.elts}
        break
    sys.exit(f"error: _AGGREGATOR_PROVIDERS in {MODEL_NORMALIZE_PY} at {src.mode} "
             f"is missing or not a literal set of strings — its shape changed and "
             f"this script must be updated, not guessed past")


MODELS_DEV_PY = "agent/models_dev.py"


def parse_models_dev_map(src):
    """``PROVIDER_TO_MODELS_DEV`` from agent/models_dev.py (a plain annotated
    dict literal at v2026.9.7:108; :107 is the section comment above it).

    FAILS CLOSED, exactly as `parse_hermes` does for ALIASES: the only benign
    absence is the whole FILE being missing (a pre-v0.21 checkout), which
    returns None so lane 5 can record a SKIP. A file that exists but whose
    ``PROVIDER_TO_MODELS_DEV`` is gone or is no longer a plain ``ast.Dict``
    (a rename, a comprehension, a `dict(...)` call, a module-level merge) is a
    shape change, and a shape change must never read as "nothing to compare" —
    that is the hole that let the v0.21.1 `ALIASES` comprehension pass.
    """
    text = src.read(MODELS_DEV_PY)
    if text is None:
        return None
    tree = ast.parse(text)
    for node in ast.walk(tree):
        target = node.target if isinstance(node, ast.AnnAssign) else (
            node.targets[0] if isinstance(node, ast.Assign) and node.targets else None)
        if getattr(target, "id", "") != "PROVIDER_TO_MODELS_DEV":
            continue
        if not isinstance(node.value, ast.Dict):
            sys.exit(f"error: PROVIDER_TO_MODELS_DEV in {MODELS_DEV_PY} at {src.mode} "
                     f"is a {type(node.value).__name__}, not a dict literal — the "
                     f"table changed shape; teach lane 5 the new shape")
        pairs = {k.value: v.value for k, v in zip(node.value.keys, node.value.values)
                 if isinstance(k, ast.Constant) and isinstance(v, ast.Constant)}
        if not pairs:
            sys.exit(f"error: PROVIDER_TO_MODELS_DEV in {MODELS_DEV_PY} at {src.mode} "
                     f"parsed to zero literal entries — the table changed shape")
        return pairs
    sys.exit(f"error: PROVIDER_TO_MODELS_DEV not found in {MODELS_DEV_PY} at "
             f"{src.mode} — it was renamed or moved; teach lane 5 where it went")


# auth_type values models_catalog_static.py refuses to auto-append (they need
# bespoke picker UX). Mirrored verbatim from its skip set at v2026.9.7:360-362.
PLUGIN_PROVIDER_SKIP_AUTH = {
    "oauth_device_code", "oauth_external", "external_process", "aws_sdk",
    "copilot", "vertex",
}


def _registered_profile_kwargs(arg, assigned):
    """Keyword arguments of the profile one `register_provider(<arg>)` call
    registers, or {} when they can't be read statically.

    Two shapes are readable: the module-level binding most bundled plugins use
    (`p = XProfile(name=...)` then `register_provider(p)`), and the inline
    construction several adopted at v0.21.6 (`register_provider(XProfile(
    name=..., aliases=...))`, e.g. lmstudio / solstice / tencent-tokenhub).
    Either way the keywords are read off the constructor call; a factory that
    takes the name positionally (kimi-coding's `_kimi(...)`) yields no `name`
    keyword, so the caller still reports it rather than guessing.
    """
    if isinstance(arg, ast.Name):
        call = assigned.get(arg.id)
    elif isinstance(arg, ast.Call):
        call = arg
    else:
        call = None
    return {kw.arg: kw.value for kw in call.keywords} if call else {}


def _plugin_profile_bindings(src, root, entry, tree):
    """{name: constructor Call} for the profiles a plugin's `__init__.py` can name.

    Module-level `<var> = XProfile(...)` in `__init__.py` itself, plus — since
    v0.23.5 merged gemini + solstice into `plugins/model-providers/google/` —
    profiles `__init__.py` only imports from a sibling module of the same
    package (`from .api_key import gemini` then `register_provider(gemini)`),
    read from that sibling at the same revision. An unreadable or unparsable
    sibling just leaves the name unbound, so the caller still reports the
    plugin as skipped rather than guessing.
    """
    def collect(mod_tree):
        out = {}
        for node in mod_tree.body:
            if isinstance(node, ast.Assign) and isinstance(node.value, ast.Call):
                for target in node.targets:
                    if isinstance(target, ast.Name):
                        out[target.id] = node.value
        return out

    assigned = collect(tree)
    for node in tree.body:
        if not (isinstance(node, ast.ImportFrom) and node.level == 1 and node.module):
            continue
        text = src.read(f"{root}/{entry}/{node.module}.py")
        if text is None:
            continue
        try:
            sibling = collect(ast.parse(text))
        except SyntaxError:
            continue
        for alias in node.names:
            if alias.name in sibling:
                assigned.setdefault(alias.asname or alias.name, sibling[alias.name])
    return assigned


def parse_plugin_providers(src, aliases_out=None):
    """Provider ids registered by bundled model-provider plugins.

    Mirrors `hermes_cli/models_catalog_static.py:356-367`: every provider a
    plugin passes to `register_provider()` whose `auth_type` isn't in the skip
    set is appended to CANONICAL_PROVIDERS at import time, so it reaches
    Hermes's picker with no edit to the static catalog.

    Static AST only — nothing is imported or executed. Returns
    (ids, skipped_plugin_dirs); a plugin whose provider name isn't a string
    literal (e.g. kimi-coding's factory) is reported rather than guessed at.

    When `aliases_out` is a dict it is filled with {provider id: its literal
    `aliases=` spellings} (same `_str_tuple` reading lane 8 uses).
    """
    root = "plugins/model-providers"
    ids, skipped = [], set()
    for entry in src.listdir(root):
        init = src.read(f"{root}/{entry}/__init__.py")
        if init is None:
            continue
        try:
            tree = ast.parse(init)
        except SyntaxError:
            skipped.add(entry)
            continue
        # module-level `<var> = SomeProfile(name=..., auth_type=...)`
        assigned = _plugin_profile_bindings(src, root, entry, tree)
        registered = []
        for node in ast.walk(tree):
            if not isinstance(node, ast.Call) or not node.args:
                continue
            # Both call shapes: the bare `register_provider(p)` every bundled
            # plugin uses today, and the attribute form `ctx.register_provider(p)`
            # the image_gen plugins already use for their own registry. Missing
            # the second would report a live provider as unreachable.
            func = node.func
            if isinstance(func, ast.Name):
                if func.id != "register_provider":
                    continue
            elif isinstance(func, ast.Attribute):
                if func.attr != "register_provider":
                    continue
            else:
                continue
            registered.append(node.args[0])
        for arg in registered:
            # A bound or inline profile; anything else has no keywords to
            # read the name off, so it is reported rather than dropped.
            kwargs = _registered_profile_kwargs(arg, assigned)
            name_node = kwargs.get("name")
            if not isinstance(name_node, ast.Constant) or not isinstance(name_node.value, str):
                skipped.add(entry)
                continue
            auth_node = kwargs.get("auth_type")
            auth = auth_node.value if isinstance(auth_node, ast.Constant) else "api_key"
            if auth in PLUGIN_PROVIDER_SKIP_AUTH:
                continue
            ids.append(name_node.value)
            if aliases_out is not None and "aliases" in kwargs:
                aliases_out[name_node.value] = _str_tuple(kwargs["aliases"]) or []
    return ids, skipped


def unreachable_plugin_providers(registered, plugin_aliases, static_slugs,
                                 aliases, static_aliases, reachable):
    """Plugin provider ids whose every spelling is absent from `reachable`.

    Spellings of an id: itself, what either alias table maps it to, any alias
    spelling that maps to it, and the aliases its own profile declares
    (`plugin_aliases`). The last matters from v0.23.5, when `google -> gemini`
    moved from the static `_PROVIDER_ALIASES` onto the plugin profile.
    """
    alias_spellings = {}
    for alias, canon in list(aliases.items()) + list(static_aliases.items()):
        alias_spellings.setdefault(canon, set()).add(alias)

    def is_reachable(pid):
        names = {pid, aliases.get(pid, pid), static_aliases.get(pid, pid)}
        names |= alias_spellings.get(pid, set())
        names |= set(plugin_aliases.get(pid, ()))
        return bool(names & reachable)

    # A name already in the static CANONICAL_PROVIDERS list is not
    # auto-appended at all (models_catalog_static.py:360 skips it), so it is
    # not this lane's subject.
    return {pid for pid in registered
            if pid not in static_slugs and not is_reachable(pid)}


def parse_static_catalog(src):
    """(static CANONICAL_PROVIDERS slugs, _PROVIDER_ALIASES) from models_catalog_static.py.

    Two things lane 4 cannot get right without this file:

    * A plugin whose provider name is ALREADY a static ``CANONICAL_PROVIDERS``
      slug is NOT auto-appended — `models_catalog_static.py:360` skips any name
      already in ``_canonical_slugs``. ``gemini`` is exactly that case: the
      static row ("gemini", "Google AI Studio") predates the plugin, so
      reporting it as an unreachable *plugin* provider is simply wrong.
    * ``_PROVIDER_ALIASES`` is a SECOND, larger alias table than
      ``providers.py``'s ``ALIASES``, and through v0.23.4 it is the one that
      carries ``("google", "gemini")`` (from v0.23.5 that alias is declared on
      the plugin profile itself — see ``unreachable_plugin_providers``). models.dev ships the provider under the
      ``google`` key (same endpoint, same GOOGLE_API_KEY/GEMINI_API_KEY), so
      Scarf reaches it — under Hermes's alias spelling, which Hermes resolves
      back to ``gemini`` on the way in.

    Returns ([], {}) when the file is absent (pre-v0.21.1 checkout), which
    leaves lane 4 behaving exactly as it did before.
    """
    # v0.21.1 split `hermes_cli/models.py` into models_catalog_static.py et al.
    # Read the new path first, then the old one — checking only the new path
    # against a pre-v0.21.1 checkout reports "absent" for a table that is very
    # much present, which is the exact trap this cycle kept hitting.
    text = next(
        (t for t in (src.read("hermes_cli/models_catalog_static.py"),
                     src.read("hermes_cli/models.py"))
         if t is not None),
        None)
    if text is None:
        return set(), {}
    tree = ast.parse(text)
    slugs, aliases = set(), {}
    for node in ast.walk(tree):
        if not isinstance(node, (ast.Assign, ast.AnnAssign)):
            continue
        targets = node.targets if isinstance(node, ast.Assign) else [node.target]
        name = next((getattr(t, "id", "") for t in targets), "")
        if name == "CANONICAL_PROVIDERS":
            # v0.21.1: [ProviderEntry(*row) for row in ( (slug, label, desc), ... )]
            for tup in ast.walk(node.value):
                if (isinstance(tup, ast.Tuple) and tup.elts
                        and isinstance(tup.elts[0], ast.Constant)
                        and isinstance(tup.elts[0].value, str) and len(tup.elts) == 3):
                    slugs.add(tup.elts[0].value)
            # Pre-v0.21.1: a list of explicit ProviderEntry("slug", ...) calls.
            for call in ast.walk(node.value):
                if (isinstance(call, ast.Call)
                        and getattr(call.func, "id", "") == "ProviderEntry"
                        and call.args and isinstance(call.args[0], ast.Constant)
                        and isinstance(call.args[0].value, str)):
                    slugs.add(call.args[0].value)
        elif name == "_PROVIDER_ALIASES":
            # v0.21.1: dict(( (alias, canonical), ... ))
            for tup in ast.walk(node.value):
                if (isinstance(tup, ast.Tuple) and len(tup.elts) == 2
                        and all(isinstance(e, ast.Constant) and isinstance(e.value, str)
                                for e in tup.elts)):
                    aliases[tup.elts[0].value] = tup.elts[1].value
            # Pre-v0.21.1: a plain {alias: canonical} dict literal.
            if isinstance(node.value, ast.Dict):
                for k, v in zip(node.value.keys, node.value.values):
                    if (isinstance(k, ast.Constant) and isinstance(k.value, str)
                            and isinstance(v, ast.Constant) and isinstance(v.value, str)):
                        aliases[k.value] = v.value
    return slugs, aliases


AUTH_PY = "hermes_cli/auth.py"
MAIN_PY = "hermes_cli/main.py"
AUTH_PLUGIN_PY = "hermes_cli/auth_plugin_providers.py"


def _str_tuple(node):
    """A tuple/list/set literal of string constants as a list, else None."""
    if not isinstance(node, (ast.Tuple, ast.List, ast.Set)):
        return None
    out = []
    for elt in node.elts:
        if not (isinstance(elt, ast.Constant) and isinstance(elt.value, str)):
            return None
        out.append(elt.value)
    return out


def _find_assign(tree, name):
    """Value node of the first `name = …` / `name: T = …` anywhere in `tree`."""
    for node in ast.walk(tree):
        if isinstance(node, ast.AnnAssign) and getattr(node.target, "id", "") == name:
            return node.value
        if (isinstance(node, ast.Assign) and len(node.targets) == 1
                and getattr(node.targets[0], "id", "") == name):
            return node.value
    return None


def parse_provider_env_vars(src):
    """Lane 6: the env-var set `_has_any_provider_configured` checks.

    Returns (vars, builtin_ids, warn_plugins). Static AST only. FAILS CLOSED:
    a missing file, a renamed/reshaped `provider_env_vars` / `_REGISTRY_ROWS` /
    `_REGISTRY_PLUGIN_SKIP`, or a registry row it can't read exits rather than
    answering from a partial set.
    """
    main_text, auth_text, plug_text = (src.read(MAIN_PY), src.read(AUTH_PY),
                                       src.read(AUTH_PLUGIN_PY))
    for path, text in ((MAIN_PY, main_text), (AUTH_PY, auth_text),
                       (AUTH_PLUGIN_PY, plug_text)):
        if text is None:
            sys.exit(f"error: {path} not found at {src.mode} — lane 6 needs it")

    fn = next((n for n in ast.walk(ast.parse(main_text))
               if isinstance(n, ast.FunctionDef) and n.name == "_has_any_provider_configured"),
              None)
    base = _str_tuple(_find_assign(fn, "provider_env_vars")) if fn else None
    if not base:
        sys.exit(f"error: `provider_env_vars` literal in _has_any_provider_configured "
                 f"({MAIN_PY}) not found at {src.mode} — its shape changed")
    env_vars = set(base)

    rows = _find_assign(ast.parse(auth_text), "_REGISTRY_ROWS")
    if not isinstance(rows, ast.Tuple) or not rows.elts:
        sys.exit(f"error: `_REGISTRY_ROWS` tuple not found in {AUTH_PY} at {src.mode}")
    builtin_ids = set()
    for row in rows.elts:
        if isinstance(row, ast.Tuple):
            # _api_key_provider(id, name, base_url, api_key_env_vars[, url_var[, auth_type]])
            if len(row.elts) < 4 or not isinstance(row.elts[0], ast.Constant):
                sys.exit(f"error: unreadable _REGISTRY_ROWS tuple row in {AUTH_PY}")
            pid, keys = row.elts[0].value, _str_tuple(row.elts[3])
            auth = "api_key"
            if len(row.elts) >= 6:
                if not isinstance(row.elts[5], ast.Constant):
                    sys.exit(f"error: non-literal auth_type for '{pid}' in {AUTH_PY}")
                auth = row.elts[5].value
        elif isinstance(row, ast.Call) and getattr(row.func, "id", "") == "ProviderConfig":
            if len(row.args) < 3 or not all(isinstance(a, ast.Constant) for a in row.args[:3]):
                sys.exit(f"error: unreadable ProviderConfig row in {AUTH_PY}")
            pid, auth = row.args[0].value, row.args[2].value
            kw = {k.arg: k.value for k in row.keywords}
            keys = _str_tuple(kw["api_key_env_vars"]) if "api_key_env_vars" in kw else []
        else:
            sys.exit(f"error: unknown _REGISTRY_ROWS row shape in {AUTH_PY} at {src.mode}")
        if keys is None:
            sys.exit(f"error: non-literal api_key_env_vars for '{pid}' in {AUTH_PY}")
        builtin_ids.add(pid)
        if auth == "api_key":
            env_vars |= set(keys)

    skip_node = _find_assign(ast.parse(plug_text), "_REGISTRY_PLUGIN_SKIP")
    skip = (_str_tuple(skip_node.args[0])
            if isinstance(skip_node, ast.Call) and len(skip_node.args) == 1 else None)
    if skip is None:
        sys.exit(f"error: `_REGISTRY_PLUGIN_SKIP` frozenset literal not found in "
                 f"{AUTH_PLUGIN_PY} at {src.mode}")

    warn_plugins = set()
    root = "plugins/model-providers"
    for entry in src.listdir(root):
        init = src.read(f"{root}/{entry}/__init__.py")
        if init is None:
            continue
        try:
            tree = ast.parse(init)
        except SyntaxError:
            warn_plugins.add(entry)
            continue
        assigned = _plugin_profile_bindings(src, root, entry, tree)
        for node in ast.walk(tree):
            if not (isinstance(node, ast.Call) and node.args):
                continue
            fname = getattr(node.func, "id", None) or getattr(node.func, "attr", None)
            if fname != "register_provider":
                continue
            kw = _registered_profile_kwargs(node.args[0], assigned)
            name = kw.get("name")
            if not (isinstance(name, ast.Constant) and isinstance(name.value, str)):
                warn_plugins.add(entry)
                continue
            if name.value in builtin_ids or name.value in skip:
                continue  # never mirrored (sync skips existing rows)
            auth = kw.get("auth_type")
            auth = auth.value if isinstance(auth, ast.Constant) else ("api_key" if auth is None else None)
            if auth is None:
                warn_plugins.add(entry)
                continue
            if auth != "api_key":
                continue
            profile_vars = _str_tuple(kw["env_vars"]) if "env_vars" in kw else []
            if profile_vars is None:
                warn_plugins.add(entry)
                continue
            # `_api_key_env_fields`: drop *_URL vars (keep all if nothing is left).
            keys = [v for v in profile_vars if not v.endswith("_URL")] or profile_vars
            env_vars |= set(keys)
    return env_vars, builtin_ids, warn_plugins


RUNTIME_PROVIDER_PY = "hermes_cli/runtime_provider.py"
RUNTIME_PROVIDER_CUSTOM_PY = "hermes_cli/runtime_provider_custom.py"


def _dict_of_strs(node):
    """A {str: str} dict literal as a dict, else None."""
    if not isinstance(node, ast.Dict):
        return None
    out = {}
    for k, v in zip(node.keys, node.values):
        if not (isinstance(k, ast.Constant) and isinstance(k.value, str)
                and isinstance(v, ast.Constant) and isinstance(v.value, str)):
            return None
        out[k.value] = v.value
    return out


def parse_routable_providers(src, builtin_ids):
    """Lane 8: every `model.provider` spelling Hermes's runtime can route.

    Emulates `resolve_runtime_provider` (hermes_cli/runtime_provider.py) for a
    requested name, statically:

    * the shortcuts decided on the name alone — `moa` and `_VERTEX_NAMES` —
      and `_DIRECT_API_BASE_URLS` (runtime_provider_custom.py), which turns
      `openai` into a `custom` endpoint before `resolve_provider` sees it;
    * `auth.resolve_provider`: `openrouter`/`custom`, or a name that, after
      `_plugin_aliases()` (auth.py `_PROVIDER_ALIASES` first, then every
      plugin profile's `aliases` via setdefault), is a PROVIDER_REGISTRY key;
    * the registry is the `_REGISTRY_ROWS` ids plus what
      `sync_plugin_provider_registry` (auth_plugin_providers.py) mirrors in:
      a bundled plugin whose name is neither a built-in row nor in
      `_REGISTRY_PLUGIN_SKIP` (an `api_key` plugin needs env_vars), together
      with its aliases (never stealing an existing key);
    * `auto` (config default) as `is_runtime_provider_routable` counts it.

    `custom:<name>` and named `providers:` entries are config-dependent and
    handled in Swift, not listed. User plugins under $HERMES_HOME can add more
    at runtime; nothing static can see those. Returns (ids, warn_plugins).
    FAILS CLOSED on a table whose shape changed.
    """
    auth_text = src.read(AUTH_PY)
    plug_text = src.read(AUTH_PLUGIN_PY)
    rp_text = src.read(RUNTIME_PROVIDER_PY)
    rpc_text = src.read(RUNTIME_PROVIDER_CUSTOM_PY)
    for path, text in ((AUTH_PY, auth_text), (AUTH_PLUGIN_PY, plug_text),
                       (RUNTIME_PROVIDER_PY, rp_text),
                       (RUNTIME_PROVIDER_CUSTOM_PY, rpc_text)):
        if text is None:
            sys.exit(f"error: {path} not found at {src.mode} — lane 8 needs it")
    core_aliases = _dict_of_strs(_find_assign(ast.parse(auth_text), "_PROVIDER_ALIASES"))
    if core_aliases is None:
        sys.exit(f"error: `_PROVIDER_ALIASES` dict literal not found in {AUTH_PY} "
                 f"at {src.mode} — its shape changed")
    vertex = _str_tuple(_find_assign(ast.parse(rp_text), "_VERTEX_NAMES"))
    if vertex is None:
        sys.exit(f"error: `_VERTEX_NAMES` tuple not found in {RUNTIME_PROVIDER_PY} "
                 f"at {src.mode}")
    direct = _dict_of_strs(_find_assign(ast.parse(rpc_text), "_DIRECT_API_BASE_URLS"))
    if direct is None:
        sys.exit(f"error: `_DIRECT_API_BASE_URLS` dict literal not found in "
                 f"{RUNTIME_PROVIDER_CUSTOM_PY} at {src.mode}")
    skip_node = _find_assign(ast.parse(plug_text), "_REGISTRY_PLUGIN_SKIP")
    skip = (_str_tuple(skip_node.args[0])
            if isinstance(skip_node, ast.Call) and len(skip_node.args) == 1 else None)
    if skip is None:
        sys.exit(f"error: `_REGISTRY_PLUGIN_SKIP` frozenset literal not found in "
                 f"{AUTH_PLUGIN_PY} at {src.mode}")

    registry = set(builtin_ids)
    plugin_aliases = []  # (alias, name) in discovery order
    warn_plugins = set()
    root = "plugins/model-providers"
    for entry in src.listdir(root):
        init = src.read(f"{root}/{entry}/__init__.py")
        if init is None:
            continue
        try:
            tree = ast.parse(init)
        except SyntaxError:
            warn_plugins.add(entry)
            continue
        assigned = _plugin_profile_bindings(src, root, entry, tree)
        for node in ast.walk(tree):
            if not (isinstance(node, ast.Call) and node.args):
                continue
            fname = getattr(node.func, "id", None) or getattr(node.func, "attr", None)
            if fname != "register_provider":
                continue
            kw = _registered_profile_kwargs(node.args[0], assigned)
            name = kw.get("name")
            if not (isinstance(name, ast.Constant) and isinstance(name.value, str)):
                warn_plugins.add(entry)
                continue
            aliases = _str_tuple(kw["aliases"]) if "aliases" in kw else []
            if aliases is None:
                warn_plugins.add(entry)
                continue
            plugin_aliases += [(a, name.value) for a in aliases]
            if name.value in builtin_ids or name.value in skip:
                continue
            auth = kw.get("auth_type")
            auth = auth.value if isinstance(auth, ast.Constant) else ("api_key" if auth is None else None)
            if auth is None:
                warn_plugins.add(entry)
                continue
            if auth == "api_key":
                env = _str_tuple(kw["env_vars"]) if "env_vars" in kw else []
                if env is None:
                    warn_plugins.add(entry)
                    continue
                if not env:
                    continue
            registry.add(name.value)
            registry |= set(aliases)  # mirror_aliases: only adds missing keys
    alias_map = dict(core_aliases)
    for alias, name in plugin_aliases:
        alias_map.setdefault(alias, name)

    def resolves(pid):
        target = alias_map.get(pid, pid)
        return target in ("openrouter", "custom") or target in registry

    candidates = registry | set(alias_map) | {"openrouter", "custom"}
    ids = {pid for pid in candidates if resolves(pid)}
    ids |= {"auto", "moa"} | set(vertex) | set(direct)
    return ids, warn_plugins


def parse_manifest_yaml(text, where):
    """The subset of YAML the optional-mcps manifests use, as nested dicts/lists.

    Block mappings, block sequences (of scalars or of mappings), `>`/`|`
    block scalars (with `-`/`+` chomping), plain / single- / double-quoted
    scalars, `true`/`false`/integers, and full-line or ` #` comments. Anything
    else (flow `[...]`/`{...}` collections, anchors, tags) exits: a manifest
    this cannot read must not pass as an empty one.
    """
    lines = text.splitlines()

    def strip_comment(value):
        if value[:1] in ("'", '"'):
            # A quoted scalar may be followed by ` # comment`; keep the quotes.
            m = re.match(r'^("(?:[^"\\]|\\.)*"|'
                         r"'(?:[^']|'')*')(\s+#.*)?\s*$", value)
            if not m:
                sys.exit(f"error: {where}: can't read the quoted scalar {value!r} — teach lane 7")
            return m.group(1)
        cut = re.search(r"\s#", value)
        return value[:cut.start()].rstrip() if cut else value

    def scalar(raw):
        raw = strip_comment(raw.strip())
        if raw == "":
            return None
        if raw[0] in "[{&*!|>":
            sys.exit(f"error: {where}: unsupported YAML construct {raw!r} — teach lane 7")
        if raw[0] == '"':
            return json.loads(raw)
        if raw[0] == "'":
            return raw[1:-1].replace("''", "'")
        if raw in ("true", "false"):
            return raw == "true"
        if re.fullmatch(r"-?\d+", raw):
            return int(raw)
        return raw

    items = []  # (indent, text) of significant lines, keeping block scalars raw
    i = 0
    while i < len(lines):
        line = lines[i]
        if not line.strip() or line.lstrip().startswith("#"):
            i += 1
            continue
        indent = len(line) - len(line.lstrip(" "))
        items.append((indent, line.strip(), i))
        i += 1

    def block_scalar(style, start_index, parent_indent):
        body, j = [], start_index + 1
        while j < len(lines):
            ln = lines[j]
            if ln.strip() and len(ln) - len(ln.lstrip(" ")) <= parent_indent:
                break
            body.append(ln)
            j += 1
        while body and not body[-1].strip():
            body.pop()
        pad = min((len(b) - len(b.lstrip(" ")) for b in body if b.strip()), default=0)
        body = [b[pad:] for b in body]
        if style.startswith(">"):
            text_ = " ".join(b.strip() for b in body if b.strip())
        else:
            text_ = "\n".join(body)
        return text_ if style.endswith("-") else text_ + "\n"

    pos = 0

    def parse_node(indent):
        nonlocal pos
        if pos >= len(items):
            return None
        if items[pos][1].startswith("- ") or items[pos][1] == "-":
            return parse_seq(items[pos][0])
        return parse_map(items[pos][0])

    def parse_value(rest, own_indent, line_index):
        """The value after `key:` or `- `; `rest` is the text after the colon/dash."""
        nonlocal pos
        rest = strip_comment(rest.strip())
        if rest in (">", ">-", ">+", "|", "|-", "|+"):
            end_line = line_index
            value = block_scalar(rest, line_index, own_indent)
            # Skip the items that belonged to the block scalar.
            while pos < len(items) and items[pos][0] > own_indent:
                pos += 1
            return value
        if rest == "":
            if pos < len(items) and (items[pos][0] > own_indent
                                     or (items[pos][0] == own_indent and items[pos][1].startswith("- "))):
                return parse_node(items[pos][0])
            return None
        return scalar(rest)

    def parse_map(indent):
        nonlocal pos
        out = {}
        while pos < len(items) and items[pos][0] == indent and not items[pos][1].startswith("- "):
            _, text_, line_index = items[pos]
            m = re.match(r"^([A-Za-z0-9_.-]+):(?:\s+(.*))?$", text_)
            if not m:
                sys.exit(f"error: {where}:{line_index + 1}: can't read {text_!r} — teach lane 7")
            pos += 1
            out[m.group(1)] = parse_value(m.group(2) or "", indent, line_index)
        return out

    def parse_seq(indent):
        nonlocal pos
        out = []
        while pos < len(items) and items[pos][0] == indent and (items[pos][1].startswith("- ") or items[pos][1] == "-"):
            _, text_, line_index = items[pos]
            rest = text_[1:].lstrip()
            if re.match(r"^[A-Za-z0-9_.-]+:(\s|$)", rest):
                # A mapping item: re-read this line as a key at the dash's content column.
                col = indent + (len(text_) - len(rest))
                items[pos] = (col, rest, line_index)
                out.append(parse_map(col))
            else:
                pos += 1
                out.append(parse_value(rest, indent, line_index))
        return out

    result = parse_node(0)
    if pos != len(items):
        sys.exit(f"error: {where}:{items[pos][2] + 1}: unexpected indentation — teach lane 7")
    return result or {}


MCP_WEB_ROUTER_PY = "hermes_cli/web_routers/mcp.py"
MCP_PARSER_PY = "hermes_cli/subcommands/mcp.py"


def mcp_catalog_removed(src):
    """Lane 7 at a tag with no optional-mcps/: None when Hermes never had the
    catalog (pre-catalog), else the list of problems with its REMOVAL (empty
    = removed cleanly). v1.0.0 deleted it and left the dashboard routes as a
    tombstone, `list_removed_catalog` / "The MCP catalog was removed"
    (hermes_cli/web_routers/mcp.py:396-408 @ v1.0.0), and `hermes mcp` lost
    `catalog` and `install` (hermes_cli/subcommands/mcp.py:19-67 @ v1.0.0;
    `catalog` is :65 @ v0.23.6). Scarf then writes presets itself
    (`OptionalMCPCatalog.entries(for:)`), so neither verb may come back
    without the manifests it installs from."""
    router = src.read(MCP_WEB_ROUTER_PY)
    if router is None or not re.search(r"^async def list_removed_catalog\(", router, re.M):
        return None
    parser = src.read(MCP_PARSER_PY)
    if parser is None:
        sys.exit(f"error: {MCP_PARSER_PY} not found at {src.mode} — teach lane 7 where "
                 f"`hermes mcp` is parsed now")
    return [f"`hermes mcp {verb}` is a subcommand again but there is no "
            f"{OPTIONAL_MCPS_DIR}/ — teach lane 7"
            for verb in ("catalog", "install")
            if re.search(r'add_parser\(\s*"' + verb + r'"', parser)]


def parse_optional_mcps(src):
    """{name: manifest-dict} for every optional-mcps/<dir>/manifest.yaml."""
    out = {}
    for d in src.listdir(OPTIONAL_MCPS_DIR):
        text = src.read(f"{OPTIONAL_MCPS_DIR}/{d}/manifest.yaml")
        if text is None:
            continue  # README or a helper file, not an entry
        manifest = parse_manifest_yaml(text, f"{OPTIONAL_MCPS_DIR}/{d}/manifest.yaml")
        name = manifest.get("name")
        if not isinstance(name, str) or not name:
            sys.exit(f"error: {OPTIONAL_MCPS_DIR}/{d}/manifest.yaml has no name at {src.mode}")
        out[name] = manifest
    return out


def env_signature(name, secret, required):
    """One install prompt as lane 7 compares it: `NAME`, plus `:plain` for a
    non-secret and `:optional` for a non-required one."""
    return name + ("" if secret else ":plain") + ("" if required else ":optional")


def manifest_fields(m):
    """The fields lane 7 compares, from one manifest."""
    transport = m.get("transport") or {}
    auth = m.get("auth") or {}
    tools = m.get("tools") or {}
    return {
        "description": " ".join(str(m.get("description") or "").split()),
        "transport": transport.get("type"),
        "url": transport.get("url"),
        "auth": auth.get("type"),
        # name, then "plain" for a non-secret and "optional" for a
        # non-required one (Hermes defaults both flags to true).
        "env": [env_signature(e.get("name"), e.get("secret", True), e.get("required", True))
                for e in (auth.get("env") or [])],
        "default_enabled": list(tools.get("default_enabled") or []),
        "default_excluded": list(tools.get("default_excluded") or []),
    }


def swift_catalog_entries():
    """{name: fields} for OptionalMCPCatalog.entries, in lane 7's shape."""
    block = "\n".join(swift_block(MCP_CATALOG_SWIFT, "public static let entries",
                                  close_pattern=r"^    \]\s*$"))
    chunks = block.split("OptionalMCPCatalogEntry(")[1:]
    if not chunks:
        sys.exit(f"error: no entries parsed from OptionalMCPCatalog.entries in {MCP_CATALOG_SWIFT}")
    out = {}

    def strings(pattern, chunk):
        m = re.search(pattern + r"\s*\[(.*?)\]", chunk, re.S)
        return re.findall(r'"((?:[^"\\]|\\.)*)"', m.group(1)) if m else []

    for chunk in chunks:
        name = re.search(r'name:\s*"([^"]+)"', chunk)
        if not name:
            sys.exit(f"error: an OptionalMCPCatalog entry has no name: {chunk[:80]!r}")
        desc = re.search(r'description:\s*"((?:[^"\\]|\\.)*)"', chunk)
        transport = re.search(r"transport:\s*\.(\w+)", chunk)
        auth = re.search(r"authKind:\s*\.(\w+)", chunk)
        url = re.search(r'url:\s*(nil|"([^"]*)")', chunk)
        auth_map = {"oauth": "oauth", "apiKey": "api_key", "none": "none"}
        out[name.group(1)] = {
            "description": json.loads('"' + desc.group(1) + '"') if desc else "",
            "transport": transport.group(1) if transport else None,
            "url": url.group(2) if url and url.group(1) != "nil" else None,
            "auth": auth_map.get(auth.group(1)) if auth else None,
            "env": [env_signature(m.group(1), "isSecret: false" not in seg, "isRequired: false" not in seg)
                    for seg in chunk.split(".init(")[1:]
                    for m in [re.match(r'\s*name:\s*"([^"]+)"', seg)] if m]
                   or strings(r"requiredEnvVars:", chunk),
            "default_enabled": strings(r"defaultEnabledTools:", chunk),
            "default_excluded": strings(r"defaultExcludedTools:", chunk),
        }
    return out


def swift_block(path, header, close_pattern=r"^\s*\]\s*$"):
    """Return the source lines between a declaration header and its closing bracket.

    Whole-line ``//`` comments are dropped: every lane below reads the block
    with a `"a": "b"` regex, and a doc comment that QUOTES an entry (as
    `capabilityProviderOverrides` does when it explains why `meta-ai` is
    there) is otherwise indistinguishable from the entry itself — deleting
    the real line then leaves the lane silently passing. Only lines that
    START with `//` are removed, so a `"https://…"` doc URL in a value
    survives intact.
    """
    lines = [l for l in open(path).read().splitlines()
             if not l.lstrip().startswith("//")]
    start = next((i for i, l in enumerate(lines) if header in l), None)
    if start is None:
        sys.exit(f"error: '{header}' not found in {path}")
    block = []
    for line in lines[start + 1:]:
        if re.match(close_pattern, line):
            return block
        block.append(line)
    sys.exit(f"error: unterminated block for '{header}' in {path}")


# Providers that LEFT CORE for a catalog plugin (HermesLeftCorePlugin.swift).
# Scarf keeps their rows for older hosts and offers them on a left-core host
# only when $HERMES_HOME/plugins/<plugin> exists, so at a left-core tag they are
# plugin-gated, not stale: `check` drops them from the "Scarf has extra" side
# and records a GATED line instead of a FAIL.
#
# GitHub Copilot left at v0.22.6 for `github-copilot`: `_COPILOT_API` /
# `_COPILOT_ACP` (hermes_cli/left_core_migration.py:339-340 @ v0.23.0) and the
# tokens only it read (:353-358). The marker is the catalog entry itself,
# absent at v0.22.5 and present from v0.22.6.
COPILOT_PLUGIN_CATALOG = "plugin-catalog/github-copilot.yaml"
COPILOT_LEFT_CORE_IDS = {
    "copilot", "github-copilot", "github-models", "github-model", "github",
    "copilot-acp", "github-copilot-acp", "copilot-acp-agent",
    "COPILOT_GITHUB_TOKEN", "GH_TOKEN", "GITHUB_TOKEN",
}
# Google left at v1.0.0 for `google`. Its catalog entry is no marker (the file
# names `requires_hermes: ">=0.23.6"`); the `LeftCoreFeature(plugin="google")`
# row is (hermes_cli/left_core_migration/rows.py:224-239 @ v1.0.0, absent at
# v0.23.6, where `_GOOGLE_PROVIDERS` was only "prepared ahead of cutover",
# provider_use.py:124 @ v0.23.6). Its names are READ from that row at the tag:
# `providers=` and the `private_env` / `secret_env` credentials.
LEFT_CORE_ROWS_PY = "hermes_cli/left_core_migration/rows.py"
LEFT_CORE_PROVIDER_USE_PY = "hermes_cli/left_core_migration/provider_use.py"


def _resolve_str_tuple(node, trees, where):
    """A literal string tuple, a module-level name bound to one (looked up in
    `trees`), or a `+` of those, as a list. Anything else exits."""
    if isinstance(node, ast.BinOp) and isinstance(node.op, ast.Add):
        return (_resolve_str_tuple(node.left, trees, where)
                + _resolve_str_tuple(node.right, trees, where))
    if isinstance(node, ast.Name):
        bound = next((v for v in (_find_assign(t, node.id) for t in trees) if v is not None), None)
        if bound is None:
            sys.exit(f"error: {where}: '{node.id}' is not bound in {LEFT_CORE_ROWS_PY} or "
                     f"{LEFT_CORE_PROVIDER_USE_PY} — teach the left-core gate")
        return _resolve_str_tuple(bound, trees, where)
    values = _str_tuple(node)
    if values is None:
        sys.exit(f"error: {where}: not a literal string tuple — teach the left-core gate")
    return values


def left_core_row_names(src, plugin):
    """The provider ids and credential env vars the `LeftCoreFeature(plugin=…)`
    row hands to `plugin`, or None when this tag has no such row (the feature
    is still core there)."""
    rows = src.read(LEFT_CORE_ROWS_PY)
    if rows is None:
        return None
    trees = [ast.parse(rows)]
    use = src.read(LEFT_CORE_PROVIDER_USE_PY)
    if use is not None:
        trees.append(ast.parse(use))
    for node in ast.walk(trees[0]):
        if not (isinstance(node, ast.Call) and getattr(node.func, "id", "") == "LeftCoreFeature"):
            continue
        kw = {k.arg: k.value for k in node.keywords if k.arg}
        if not (isinstance(kw.get("plugin"), ast.Constant) and kw["plugin"].value == plugin):
            continue
        where = f"{LEFT_CORE_ROWS_PY} row '{plugin}' at {src.mode}"
        if "providers" not in kw:
            sys.exit(f"error: {where} declares no providers= — teach the left-core gate")
        names = set()
        for field in ("providers", "private_env", "secret_env"):
            if field in kw:
                names.update(_resolve_str_tuple(kw[field], trees, f"{where} {field}="))
        return names
    return None


# (plugin, names it owns at this tag or None while the feature is core).
LEFT_CORE_PLUGINS = (
    ("github-copilot", lambda src: set(COPILOT_LEFT_CORE_IDS)
     if src.read(COPILOT_PLUGIN_CATALOG) is not None else None),
    ("google", lambda src: left_core_row_names(src, "google")),
)
plugin_gated = {}  # name -> plugin, filled by main() for each plugin left core at the tag
gated = []
removed = []  # lane 7's "catalog removed at this tag" result


def check(lane, scarf, hermes, missing_msg, extra_msg):
    missing = sorted(set(hermes) - set(scarf))
    extra = sorted(set(scarf) - set(hermes))
    left = sorted(set(extra) & set(plugin_gated))
    for plugin in sorted({plugin_gated[n] for n in left}):
        names = [n for n in left if plugin_gated[n] == plugin]
        gated.append(f"[{lane}] plugin-gated (left core, `{plugin}` plugin): {', '.join(names)}")
    extra = [e for e in extra if e not in plugin_gated]
    if missing:
        failures.append(f"[{lane}] {missing_msg}: {', '.join(missing)}")
    if extra:
        failures.append(f"[{lane}] {extra_msg}: {', '.join(extra)}")
    return not (missing or extra)


def build_parser():
    p = argparse.ArgumentParser(
        description="Diff Scarf's mirrored Hermes provider tables against hermes source.")
    p.add_argument("checkout", nargs="?", default=DEFAULT_HERMES,
                   help="hermes-agent checkout (default: $HERMES_SRC, then "
                        "~/.hermes/hermes-agent)")
    mode = p.add_mutually_exclusive_group()
    mode.add_argument("--tag", default=HERMES_TARGET_TAG,
                      help=f"read Hermes files at this git tag via `git show` "
                           f"(default: {HERMES_TARGET_TAG})")
    mode.add_argument("--worktree", action="store_true",
                      help="read the checkout's working tree instead of a tag "
                           "(local development only — the result is only as "
                           "trustworthy as whatever is checked out)")
    p.add_argument("--allow-skip", action="store_true",
                   help="let a lane that cannot run (e.g. no models.dev cache) "
                        "leave the verdict at OK; the default is strict")
    return p


def main(argv=None):
    args = build_parser().parse_args(argv)
    # The verdict accumulators are module-level (every lane appends to them);
    # clear them so a second call in one process can't inherit the first's.
    del failures[:], warnings[:], skipped[:], gated[:], removed[:]
    plugin_gated.clear()
    src = HermesSource(args.checkout, None if args.worktree else args.tag)
    src.validate()
    for plugin, owned in LEFT_CORE_PLUGINS:
        plugin_gated.update(dict.fromkeys(owned(src) or (), plugin))
    print(f"reading hermes from {src.mode}")
    if src.tag is None:
        # In tag mode the tag IS the provenance; in worktree mode this line is
        # the only record of what was actually measured.
        desc = src.describe()
        if desc:
            print(f"working-tree version: {desc}")

    aliases, overlay_keys, aggregators = parse_hermes(src)

    # Lane 1: providerAliases <-> ALIASES (minus identity entries)
    hermes_aliases = {k: v for k, v in aliases.items() if k != v}
    swift_aliases = dict(
        re.findall(r'"([^"]+)"\s*:\s*"([^"]+)"',
                   "\n".join(swift_block(CATALOG_SWIFT, "let providerAliases"))))
    check("aliases", swift_aliases, hermes_aliases,
          "Hermes ALIASES missing from providerAliases",
          "providerAliases entries not in Hermes ALIASES")
    wrong = {k: (swift_aliases[k], hermes_aliases[k])
             for k in swift_aliases if hermes_aliases.get(k) not in (None, swift_aliases[k])}
    for k, (got, want) in sorted(wrong.items()):
        failures.append(f"[aliases] '{k}' maps to '{got}' in Swift but '{want}' in Hermes")

    # Lane 2: aggregatorProviders <-> is_aggregator=True overlays
    #         UNION model_normalize._AGGREGATOR_PROVIDERS (canonicalised)
    swift_aggs = set(
        re.findall(r'"([^"]+)"',
                   "\n".join(swift_block(PREFLIGHT_SWIFT, "let aggregatorProviders"))))
    normalize_aggs = parse_normalize_aggregators(src)
    expected_aggs = set(aggregators)
    if normalize_aggs is None:
        skipped.append(f"lane 2 (aggregators, model_normalize half): "
                       f"{MODEL_NORMALIZE_PY} does not exist at {src.mode}")
    else:
        # model_normalize spells them as Hermes's runtime provider ids
        # (`ai-gateway`, `kilocode`); Swift's set is keyed on CANONICAL ids,
        # so resolve through ALIASES first (ai-gateway -> vercel,
        # kilocode -> kilo).
        expected_aggs |= {aliases.get(p, p) for p in normalize_aggs}
    check("aggregators", swift_aggs, expected_aggs,
          "Hermes aggregators missing from ModelPreflight.aggregatorProviders",
          "aggregatorProviders entries Hermes marks neither is_aggregator nor "
          "lists in model_normalize._AGGREGATOR_PROVIDERS")

    # Plugin-registered providers are lane 4's subject, but lane 3 needs the set
    # too: `overlayOnlyProviders` deliberately mirrors them, and they are not
    # HERMES_OVERLAYS entries, so without this they read as stale entries.
    static_slugs, static_aliases = parse_static_catalog(src)
    plugin_declared_aliases = {}
    registered, plugin_skipped = parse_plugin_providers(src, plugin_declared_aliases)
    plugin_provider_ids = set(registered)

    # Lane 3: overlayOnlyProviders keys <-> overlays absent from models.dev
    swift_overlays = set(
        re.findall(r'^\s*"([^"]+)"\s*:\s*HermesProviderOverlay\(',
                   "\n".join(swift_block(CATALOG_SWIFT, "let overlayOnlyProviders")),
                   re.MULTILINE))
    if os.path.exists(MODELS_DEV_CACHE):
        catalog_ids = set(json.load(open(MODELS_DEV_CACHE)).keys())
        expected = set(overlay_keys) - catalog_ids
        for pid in sorted(expected - swift_overlays):
            failures.append(
                f"[overlay-only] Hermes overlay '{pid}' isn't in models.dev or "
                f"overlayOnlyProviders — the picker can't reach it")
        for pid in sorted(swift_overlays - expected):
            if pid in overlay_keys:
                warnings.append(
                    f"[overlay-only] '{pid}' is now in models.dev; the Scarf overlay "
                    f"is dormant fallback (deliberate — kept for stale-cache hosts, "
                    f"see the entry's comment in ModelCatalogService.swift)")
            elif pid in plugin_provider_ids:
                pass  # A lane-4 entry: a bundled plugin provider, mirrored on purpose.
            elif pid in plugin_gated:
                gated.append(f"[overlay-only] '{pid}' plugin-gated (left core, "
                             f"`{plugin_gated[pid]}` plugin)")
            else:
                failures.append(
                    f"[overlay-only] '{pid}' is not a Hermes overlay at all — stale entry")
    else:
        skipped.append(f"lane 3 (overlay-only): {MODELS_DEV_CACHE} not found — "
                       f"Hermes writes it on its first models.dev fetch "
                       f"(agent/models_dev.py), so use this host after Hermes "
                       f"has run once")

    # Lane 4: plugin-registered providers Hermes auto-appends to the picker
    if os.path.exists(MODELS_DEV_CACHE):
        catalog_ids = set(json.load(open(MODELS_DEV_CACHE)).keys())
        # `custom` (and ollama/vllm/llamacpp) are reachable through Scarf's
        # LOCAL-provider surface, not the models.dev picker — LocalModelProviders
        # writes model.provider for them. Counting only the picker would report a
        # provider the app fully supports.
        local_ids = set(re.findall(r'providerID:\s*"([^"]+)"',
                                   open(LOCAL_PROVIDERS_SWIFT).read()))
        reachable = catalog_ids | swift_overlays | local_ids
        # A plugin's own id is often an ALIAS of the canonical id the catalog
        # (and Scarf's picker) actually carries — plugin `ai-gateway` is
        # ALIASES["ai-gateway"] = "vercel". Resolve before reporting, or every
        # such provider is a false alarm. Both alias tables are consulted:
        # providers.py's ALIASES and models_catalog_static's larger
        # _PROVIDER_ALIASES (carried google -> gemini through v0.23.4; from
        # v0.23.5 that alias lives on the plugin profile's own `aliases=`,
        # which is consulted too). See unreachable_plugin_providers.
        unreachable = unreachable_plugin_providers(
            registered, plugin_declared_aliases, static_slugs,
            aliases, static_aliases, reachable)
        for pid in sorted(unreachable):
            warnings.append(
                f"[plugin-providers] '{pid}' is registered under "
                f"plugins/model-providers/ and auto-appended to Hermes's "
                f"CANONICAL_PROVIDERS, but is absent from models.dev and from "
                f"overlayOnlyProviders — Scarf's picker can't reach it")
        if plugin_skipped:
            warnings.append(
                f"[plugin-providers] {len(plugin_skipped)} plugin(s) skipped (provider "
                f"name not a literal): {', '.join(sorted(plugin_skipped))}")
    else:
        skipped.append(f"lane 4 (plugin-providers): {MODELS_DEV_CACHE} not found — "
                       f"same cache as lane 3")

    # Lane 5: capabilityProviderOverrides <-> PROVIDER_TO_MODELS_DEV
    hermes_models_dev = parse_models_dev_map(src)
    swift_overrides = dict(
        re.findall(r'"([^"]+)"\s*:\s*"([^"]+)"',
                   "\n".join(swift_block(CATALOG_SWIFT, "let capabilityProviderOverrides"))))
    if hermes_models_dev is not None:
        def models_dev_key(pid):
            """Swift `ModelCatalogService.modelsDevProviderKey`, in Python."""
            key = pid.strip().lower()
            if key in swift_overrides:
                return swift_overrides[key]
            canonical = swift_aliases.get(key, key)
            return swift_overrides.get(canonical, canonical)

        for hermes_id, mdev_id in sorted(hermes_models_dev.items()):
            got = models_dev_key(hermes_id)
            if got != mdev_id:
                failures.append(
                    f"[models-dev] '{hermes_id}' resolves to models.dev '{got}' in Swift "
                    f"but PROVIDER_TO_MODELS_DEV says '{mdev_id}' — add it to "
                    f"capabilityProviderOverrides")
        for pid in sorted(set(swift_overrides) - set(hermes_models_dev)):
            warnings.append(
                f"[models-dev] capabilityProviderOverrides['{pid}'] has no "
                f"PROVIDER_TO_MODELS_DEV entry — a deliberate Scarf extension "
                f"(see the table's doc comment) or a stale mirror")
    else:
        skipped.append(f"lane 5 (models-dev): {MODELS_DEV_PY} does not exist at "
                       f"{src.mode} — pre-v0.21 Hermes")

    # Lane 6: providerEnvVars <-> _has_any_provider_configured's env-var set
    hermes_env_vars, _, env_warn_plugins = parse_provider_env_vars(src)
    swift_env_vars = set(re.findall(
        r'"([A-Z][A-Z0-9_]*)"',
        "\n".join(swift_block(CREDENTIALS_SWIFT, "public static let providerEnvVars"))))
    if not swift_env_vars:
        sys.exit(f"error: no entries parsed from providerEnvVars in {CREDENTIALS_SWIFT}")
    check("provider-env-vars", swift_env_vars, hermes_env_vars,
          "Hermes provider env vars missing from HermesProviderCredentials.providerEnvVars",
          "providerEnvVars entries Hermes' _has_any_provider_configured does not count")
    if env_warn_plugins:
        warnings.append(
            f"[provider-env-vars] {len(env_warn_plugins)} plugin(s) skipped (registration "
            f"not readable statically): {', '.join(sorted(env_warn_plugins))}")

    # Lane 8: HermesRoutableProviders.providerIDs <-> the names Hermes's
    #         runtime resolver accepts (S06-F1: the picker offered ~186
    #         models.dev providers that fail with "Unknown provider").
    _, builtin_ids, _ = parse_provider_env_vars(src)
    hermes_routable, routable_warn_plugins = parse_routable_providers(src, builtin_ids)
    swift_routable = set(re.findall(
        r'"([^"]+)"',
        "\n".join(swift_block(ROUTABLE_SWIFT, "static let providerIDs"))))
    if not swift_routable:
        sys.exit(f"error: no entries parsed from providerIDs in {ROUTABLE_SWIFT}")
    check("routable-providers", swift_routable, hermes_routable,
          "provider names Hermes routes missing from HermesRoutableProviders.providerIDs "
          "(the picker hides them)",
          "HermesRoutableProviders.providerIDs entries Hermes's resolver rejects "
          "(the picker offers a provider that can't chat)")
    if routable_warn_plugins:
        warnings.append(
            f"[routable-providers] {len(routable_warn_plugins)} plugin(s) skipped "
            f"(registration not readable statically; their aliases may be missing): "
            f"{', '.join(sorted(routable_warn_plugins))}")

    # Lane 7: OptionalMCPCatalog.entries <-> optional-mcps/*/manifest.yaml
    manifests = parse_optional_mcps(src)
    swift_catalog = swift_catalog_entries()
    removal = None if manifests else mcp_catalog_removed(src)
    if removal is not None:
        # Checked, not skipped: the removal itself is the result at this tag.
        for problem in removal:
            failures.append(f"[mcp-catalog] {problem}")
        if not removal:
            removed.append(f"[mcp-catalog] the catalog was removed at {src.mode} "
                           f"(tombstone in {MCP_WEB_ROUTER_PY}, no `hermes mcp "
                           f"catalog`/`install`); OptionalMCPCatalog.entries is "
                           f"Scarf's own preset list there")
    elif not manifests:
        skipped.append(f"lane 7 (mcp-catalog): no {OPTIONAL_MCPS_DIR}/ at {src.mode} "
                       f"— pre-catalog Hermes")
    else:
        check("mcp-catalog", swift_catalog, manifests,
              "catalog entries missing from OptionalMCPCatalog.entries",
              "OptionalMCPCatalog.entries not in Hermes's catalog")
        for name in sorted(manifests):
            # Scarf answers the prompts on stdin, one line each, and Hermes
            # skips a SECRET it already has (mcp_catalog.py `_prompt_env_vars`).
            # A secret before a plain prompt would then shift the later
            # answers up one prompt — a secret could land in config.yaml.
            env = manifest_fields(manifests[name])["env"]
            secret_seen = False
            for sig in env:
                if ":plain" not in sig:
                    secret_seen = True
                elif secret_seen:
                    failures.append(
                        f"[mcp-catalog] '{name}' prompts for a secret before the plain "
                        f"value {sig.split(':')[0]}: Scarf's stdin answers would shift "
                        f"when that secret is already in .env — teach installRequest")
                    break
        for name in sorted(set(swift_catalog) & set(manifests)):
            want = manifest_fields(manifests[name])
            got = swift_catalog[name]
            # A `${VAR}` url is filled from an install prompt; Scarf stores nil.
            if isinstance(want["url"], str) and re.fullmatch(r"\$\{[A-Z0-9_]+\}", want["url"]):
                want["url"] = None
            for field in ("description", "transport", "url", "auth", "env",
                          "default_enabled", "default_excluded"):
                if got[field] != want[field]:
                    failures.append(f"[mcp-catalog] '{name}' {field}: Scarf {got[field]!r} "
                                    f"but the manifest says {want[field]!r}")

    for g in gated:
        print(f"GATED {g}")
    for r in removed:
        print(f"REMOVED {r}")
    for w in warnings:
        print(f"WARN  {w}")
    for s_ in skipped:
        print(f"SKIPPED {s_}")
    for f in failures:
        print(f"FAIL  {f}")
    counts = (f"aliases={len(swift_aliases)} aggregators={len(swift_aggs)} "
              f"overlays={len(swift_overlays)} env-vars={len(swift_env_vars)} "
              f"mcp-catalog={len(swift_catalog)} routable={len(swift_routable)} "
              f"lanes={8 - len(skipped)}/8")
    if failures:
        print(f"\n{len(failures)} failure(s) — reconcile the Swift tables against "
              f"{PROVIDERS_PY} at {src.mode}")
        sys.exit(1)
    # A skipped lane is NOT a pass. Two of six lanes silently disabled is how
    # an OK verdict becomes worthless on a fresh machine; say so and exit 2
    # unless the caller has explicitly accepted a partial run.
    if skipped and not args.allow_skip:
        print(f"\nNOT-OK {len(skipped)} lane(s) could not run — re-run once the "
              f"precondition above is met, or pass --allow-skip to accept a "
              f"partial check. {counts}, read from {src.mode}")
        sys.exit(2)
    verdict = "OK   " if not skipped else "OK*  "
    print(f"{verdict} {counts} read from {src.mode}"
          + (" (partial — --allow-skip)" if skipped else ""))


if __name__ == "__main__":
    main()
