#!/usr/bin/env python3
"""Fail-closed tests for scripts/check-hermes-tables.py.

Run from the repo root:

    python3 -m unittest discover -s scripts/tests -t .

The script's whole value is that its `OK` means something, so these tests are
all about the ways it used to say OK when it should not have:

  * lane 5 returning `{}` for a table that changed SHAPE (the v0.21.1 `ALIASES`
    dict-comprehension trap, one table over);
  * lanes 3 and 4 WARN-skipping on a machine with no models.dev cache while the
    script still printed OK and exited 0 — two of the lanes silently off;
  * reading the hermes checkout's WORKING TREE, so the verdict described
    whatever someone had left checked out rather than the tag Scarf targets.
"""

import importlib.util
import os
import subprocess
import tempfile
import textwrap
import unittest
from contextlib import redirect_stderr, redirect_stdout
from io import StringIO

REPO = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
SCRIPT = os.path.join(REPO, "scripts", "check-hermes-tables.py")


def _load():
    """Import the hyphenated script as a module."""
    spec = importlib.util.spec_from_file_location("check_hermes_tables", SCRIPT)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


cht = _load()


class FakeSource:
    """Minimal HermesSource stand-in: a path -> text map."""

    mode = "fake"

    def __init__(self, files):
        self.files = files

    def read(self, relpath):
        return self.files.get(relpath)

    def listdir(self, relpath):
        return []


class LaneFiveFailsClosed(unittest.TestCase):
    """`parse_models_dev_map` must exit non-zero on any shape it can't parse."""

    def _exit_code(self, source_text):
        src = FakeSource({cht.MODELS_DEV_PY: source_text})
        with self.assertRaises(SystemExit) as ctx:
            cht.parse_models_dev_map(src)
        # sys.exit("message") carries the string; its process exit status is 1.
        return ctx.exception.code

    def test_dict_literal_parses(self):
        src = FakeSource({
            cht.MODELS_DEV_PY: 'PROVIDER_TO_MODELS_DEV: dict = {"meta-ai": "meta"}\n'})
        self.assertEqual(cht.parse_models_dev_map(src), {"meta-ai": "meta"})

    def test_dict_call_is_not_a_silent_empty(self):
        # `dict(...)` is an ast.Call, not an ast.Dict — the old code `continue`d
        # past it and the lane WARNed "not found" while exiting 0.
        code = self._exit_code('PROVIDER_TO_MODELS_DEV: dict = dict([("a", "b")])\n')
        self.assertNotEqual(code, 0)
        self.assertIn("not a dict literal", str(code))

    def test_dict_comprehension_is_not_a_silent_empty(self):
        code = self._exit_code(
            'PROVIDER_TO_MODELS_DEV: dict = {k: v for k, v in _PAIRS}\n')
        self.assertNotEqual(code, 0)
        self.assertIn("not a dict literal", str(code))

    def test_renamed_table_is_not_a_silent_empty(self):
        code = self._exit_code('PROVIDER_TO_MODELS_DEV_V2: dict = {"a": "b"}\n')
        self.assertNotEqual(code, 0)
        self.assertIn("not found", str(code))

    def test_nonliteral_entries_are_not_a_silent_empty(self):
        code = self._exit_code(
            'PROVIDER_TO_MODELS_DEV: dict = {**_BASE}\n')
        self.assertNotEqual(code, 0)

    def test_absent_file_is_a_skip_not_an_error(self):
        # Only the whole FILE being gone is benign (pre-v0.21 checkout); the
        # caller turns None into a SKIPPED lane.
        self.assertIsNone(cht.parse_models_dev_map(FakeSource({})))


class LaneTwoModelNormalizeFailsClosed(unittest.TestCase):
    """Lane 2's second source, `model_normalize._AGGREGATOR_PROVIDERS`.

    Mirroring only providers.py `is_aggregator` missed `nous` (S06-F1), so the
    lane now unions this set in — and it must fail closed exactly like the
    other parsers: a reshaped table is an exit, never a silent empty set.
    """

    def _parse(self, text):
        return cht.parse_normalize_aggregators(
            FakeSource({cht.MODEL_NORMALIZE_PY: text}))

    def test_annotated_frozenset_literal_parses(self):
        self.assertEqual(
            self._parse('_AGGREGATOR_PROVIDERS: frozenset[str] = frozenset({\n'
                        '    "openrouter", "nous", "ai-gateway", "kilocode"})\n'),
            {"openrouter", "nous", "ai-gateway", "kilocode"})

    def test_plain_assignment_and_set_literal_parse(self):
        # v2026.9.24's models_catalog_static.py spells a sibling set this way.
        self.assertEqual(self._parse('_AGGREGATOR_PROVIDERS = {"nous"}\n'), {"nous"})

    def test_absent_file_is_a_skip_not_an_error(self):
        self.assertIsNone(cht.parse_normalize_aggregators(FakeSource({})))

    def test_renamed_table_is_not_a_silent_empty(self):
        with self.assertRaises(SystemExit) as ctx:
            self._parse('_AGGREGATORS: frozenset = frozenset({"nous"})\n')
        self.assertIn("not a literal set", str(ctx.exception.code))

    def test_nonliteral_set_is_not_a_silent_empty(self):
        with self.assertRaises(SystemExit):
            self._parse('_AGGREGATOR_PROVIDERS = frozenset(_BASE | {"nous"})\n')

    def test_empty_set_is_not_a_silent_empty(self):
        with self.assertRaises(SystemExit):
            self._parse('_AGGREGATOR_PROVIDERS = frozenset()\n')


class AliasesShapeFailsClosed(unittest.TestCase):
    """Lane 1's `ALIASES` arm has the hole lane 5's was hardened against.

    Through v0.21.0 `ALIASES` is a dict literal; at v0.21.1 it is a dict
    comprehension inverting `_ALIAS_GROUPS`. A THIRD shape used to fall
    through the `elif` silently, leaving `aliases` empty — and the
    `if not aliases: aliases = alias_groups` fallback below then supplied a
    DIFFERENT table's contents, so the lane compared Scarf against
    `_ALIAS_GROUPS` while reporting on `ALIASES`.
    """

    OVERLAYS = 'HERMES_OVERLAYS: dict = {"o": Overlay()}\n'

    def _parse(self, aliases_src, groups_src=""):
        return cht.parse_hermes(FakeSource({
            cht.PROVIDERS_PY: groups_src + aliases_src + self.OVERLAYS}))

    def test_dict_literal_is_used_verbatim(self):
        aliases, _, _ = self._parse('ALIASES: dict = {"ai-gateway": "vercel"}\n')
        self.assertEqual(aliases, {"ai-gateway": "vercel"})

    def test_comprehension_is_answered_from_alias_groups(self):
        aliases, _, _ = self._parse(
            "ALIASES: dict = {a: c for c, g in _ALIAS_GROUPS.items() for a in g}\n",
            '_ALIAS_GROUPS: dict = {"vercel": ("ai-gateway",)}\n')
        self.assertEqual(aliases, {"ai-gateway": "vercel"})

    def test_a_third_shape_is_not_silently_answered_from_alias_groups(self):
        # `dict(...)` is an ast.Call. Before the fix this returned
        # `_ALIAS_GROUPS`'s contents — a wrong table, reported as `ALIASES`.
        with self.assertRaises(SystemExit) as ctx:
            self._parse('ALIASES: dict = dict(_PAIRS)\n',
                        '_ALIAS_GROUPS: dict = {"vercel": ("ai-gateway",)}\n')
        self.assertNotEqual(ctx.exception.code, 0)
        self.assertIn("neither a dict literal", str(ctx.exception.code))

    def test_a_renamed_table_is_not_silently_answered_from_alias_groups(self):
        with self.assertRaises(SystemExit) as ctx:
            self._parse('ALIASES_V2: dict = {"a": "b"}\n',
                        '_ALIAS_GROUPS: dict = {"vercel": ("ai-gateway",)}\n')
        self.assertNotEqual(ctx.exception.code, 0)

    def test_an_empty_dict_literal_is_still_an_error_not_a_substitution(self):
        # `ALIASES = {}` is a shape we understand but a table we cannot use;
        # it must not be back-filled from `_ALIAS_GROUPS` either.
        with self.assertRaises(SystemExit) as ctx:
            self._parse("ALIASES: dict = {}\n",
                        '_ALIAS_GROUPS: dict = {"vercel": ("ai-gateway",)}\n')
        self.assertNotEqual(ctx.exception.code, 0)


def _git(cwd, *args):
    subprocess.run(["git", "-C", cwd, *args], check=True,
                   capture_output=True, text=True)


class TagReadsFromGitShow(unittest.TestCase):
    """`--tag` must read the TAGGED blob, never the working tree."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.repo = self.tmp.name
        self.addCleanup(self.tmp.cleanup)
        os.makedirs(os.path.join(self.repo, "hermes_cli"))
        os.makedirs(os.path.join(self.repo, "plugins/model-providers/tagged-plugin"))
        self._write("hermes_cli/providers.py", '''
            _ALIAS_GROUPS: dict = {"vercel": ("ai-gateway",)}
            ALIASES: dict = {a: c for c, group in _ALIAS_GROUPS.items() for a in group}
            HERMES_OVERLAYS: dict = {"tagged-overlay": Overlay(is_aggregator=True)}
        ''')
        self._write("plugins/model-providers/tagged-plugin/__init__.py", "x = 1\n")
        _git(self.repo, "init", "-q")
        _git(self.repo, "config", "user.email", "t@example.com")
        _git(self.repo, "config", "user.name", "t")
        _git(self.repo, "add", "-A")
        _git(self.repo, "commit", "-qm", "tagged state")
        _git(self.repo, "tag", "v-test")
        # Now make the working tree diverge — this is the reviewer's checkout.
        self._write("hermes_cli/providers.py", '''
            _ALIAS_GROUPS: dict = {"worktree-canon": ("worktree-alias",)}
            ALIASES: dict = {a: c for c, group in _ALIAS_GROUPS.items() for a in group}
            HERMES_OVERLAYS: dict = {"worktree-overlay": Overlay()}
        ''')
        os.makedirs(os.path.join(self.repo, "plugins/model-providers/worktree-plugin"))
        self._write("plugins/model-providers/worktree-plugin/__init__.py", "x = 1\n")

    def _write(self, relpath, body):
        with open(os.path.join(self.repo, relpath), "w") as fh:
            fh.write(textwrap.dedent(body))

    def test_tag_mode_sees_the_tagged_blob(self):
        src = cht.HermesSource(self.repo, "v-test")
        src.validate()
        aliases, overlays, aggregators = cht.parse_hermes(src)
        self.assertEqual(aliases, {"ai-gateway": "vercel"})
        self.assertEqual(overlays, ["tagged-overlay"])
        self.assertEqual(aggregators, {"tagged-overlay"})
        self.assertEqual(src.listdir("plugins/model-providers"), ["tagged-plugin"])
        self.assertIn("tag v-test", src.mode)

    def test_worktree_mode_sees_the_working_tree(self):
        src = cht.HermesSource(self.repo, None)
        aliases, overlays, _ = cht.parse_hermes(src)
        self.assertEqual(aliases, {"worktree-alias": "worktree-canon"})
        self.assertEqual(overlays, ["worktree-overlay"])
        self.assertEqual(src.listdir("plugins/model-providers"),
                         ["tagged-plugin", "worktree-plugin"])
        self.assertIn("WORKING TREE", src.mode)

    def test_unknown_tag_exits_rather_than_reading_a_blank(self):
        src = cht.HermesSource(self.repo, "v-does-not-exist")
        with self.assertRaises(SystemExit) as ctx:
            src.validate()
        self.assertIn("does not exist", str(ctx.exception.code))

    def test_the_checkout_is_never_written_to(self):
        before = subprocess.run(["git", "-C", self.repo, "status", "--porcelain"],
                                capture_output=True, text=True).stdout
        head = subprocess.run(["git", "-C", self.repo, "rev-parse", "HEAD"],
                              capture_output=True, text=True).stdout
        src = cht.HermesSource(self.repo, "v-test")
        src.validate()
        cht.parse_hermes(src)
        cht.parse_plugin_providers(src)
        cht.parse_static_catalog(src)
        self.assertEqual(
            before,
            subprocess.run(["git", "-C", self.repo, "status", "--porcelain"],
                           capture_output=True, text=True).stdout)
        self.assertEqual(
            head,
            subprocess.run(["git", "-C", self.repo, "rev-parse", "HEAD"],
                           capture_output=True, text=True).stdout)


HERMES_CHECKOUT = cht.DEFAULT_HERMES


# Hermes v1.0.0 deleted optional-mcps/, so lane 7's manifest comparisons are
# exercised at the last tag that still had the catalog.
LAST_CATALOG_TAG = "v0.23.6"


def _target_tag_available(tag=None):
    if not os.path.isdir(HERMES_CHECKOUT):
        return False
    return subprocess.run(
        ["git", "-C", HERMES_CHECKOUT, "rev-parse", "--verify",
         f"{tag or cht.HERMES_TARGET_TAG}^{{commit}}"],
        capture_output=True).returncode == 0


# The script's own policy is that a lane which cannot run is NOT a pass unless
# the operator opts in with `--allow-skip` (P27). These tests are the same
# claim one level up: on a machine with no hermes-agent checkout at the target
# tag, `skipUnless` used to make the whole run print OK — a green suite that
# exercised none of the end-to-end lanes, which is exactly the "skip reads as
# pass" hole P27 closed inside the script. So the missing checkout FAILS, and
# `SCARF_ALLOW_SKIP=1` is the test-runner spelling of `--allow-skip`.
ALLOW_SKIP = os.environ.get("SCARF_ALLOW_SKIP") == "1"


def _require_target_checkout(case, tag=None):
    if _target_tag_available(tag):
        return
    reason = (f"needs a hermes-agent checkout at {HERMES_CHECKOUT} carrying "
              f"{tag or cht.HERMES_TARGET_TAG}; set SCARF_ALLOW_SKIP=1 to accept a "
              f"partial run")
    if ALLOW_SKIP:
        case.skipTest(reason)
    case.fail(reason)


class SkippedLaneIsNotAPass(unittest.TestCase):
    """A lane that cannot run must make the overall verdict non-OK by default."""

    def setUp(self):
        _require_target_checkout(self)
        self._real_cache = cht.MODELS_DEV_CACHE
        # Point the models.dev cache at a path that cannot exist: lanes 3 and 4
        # then cannot run, exactly as on a fresh machine.
        cht.MODELS_DEV_CACHE = os.path.join(
            tempfile.gettempdir(), "check-hermes-tables-absent-cache.json")
        self.assertFalse(os.path.exists(cht.MODELS_DEV_CACHE))
        self.addCleanup(setattr, cht, "MODELS_DEV_CACHE", self._real_cache)

    def _run(self, *flags):
        out, err = StringIO(), StringIO()
        code = 0
        with redirect_stdout(out), redirect_stderr(err):
            try:
                cht.main([HERMES_CHECKOUT, "--tag", cht.HERMES_TARGET_TAG, *flags])
            except SystemExit as exc:
                code = exc.code if isinstance(exc.code, int) else 1
        return code, out.getvalue() + err.getvalue()

    def test_missing_cache_is_non_zero_by_default(self):
        code, text = self._run()
        self.assertNotEqual(code, 0, text)
        self.assertIn("SKIPPED lane 3", text)
        self.assertIn("SKIPPED lane 4", text)
        self.assertIn("NOT-OK", text)

    def test_allow_skip_accepts_the_partial_run(self):
        code, text = self._run("--allow-skip")
        self.assertEqual(code, 0, text)
        self.assertIn("SKIPPED lane 3", text)
        self.assertIn("partial", text)

    def test_full_run_at_the_target_tag_is_ok(self):
        cht.MODELS_DEV_CACHE = self._real_cache
        if not os.path.exists(cht.MODELS_DEV_CACHE):
            reason = ("no models.dev cache on this machine; set "
                      "SCARF_ALLOW_SKIP=1 to accept a partial run")
            if ALLOW_SKIP:
                self.skipTest(reason)
            self.fail(reason)
        code, text = self._run()
        self.assertEqual(code, 0, text)
        self.assertIn("lanes=8/8", text)
        self.assertIn(f"tag {cht.HERMES_TARGET_TAG}", text)


class LaneTwoCatchesAMissingNous(unittest.TestCase):
    """End to end at the target tag: a Swift set without `nous` must FAIL.

    `nous` is only in `model_normalize._AGGREGATOR_PROVIDERS`, never marked
    `is_aggregator` in providers.py — so this is the case the old lane
    passed while every Nous user saw a false mismatch banner (S06-F1).
    """

    def setUp(self):
        _require_target_checkout(self)
        real = cht.PREFLIGHT_SWIFT
        text = open(real).read()
        self.assertIn('"nous",', text)
        tmp = tempfile.NamedTemporaryFile("w", suffix=".swift", delete=False)
        tmp.write(text.replace('"nous",', "", 1))
        tmp.close()
        self.addCleanup(os.unlink, tmp.name)
        cht.PREFLIGHT_SWIFT = tmp.name
        self.addCleanup(setattr, cht, "PREFLIGHT_SWIFT", real)

    def test_missing_nous_fails_the_aggregator_lane(self):
        out = StringIO()
        with redirect_stdout(out), redirect_stderr(StringIO()):
            with self.assertRaises(SystemExit) as ctx:
                cht.main([HERMES_CHECKOUT, "--tag", cht.HERMES_TARGET_TAG, "--allow-skip"])
        self.assertEqual(ctx.exception.code, 1, out.getvalue())
        self.assertIn("[aggregators] Hermes aggregators missing", out.getvalue())
        self.assertIn("nous", out.getvalue())


class LaneSixProviderEnvVars(unittest.TestCase):
    """`parse_provider_env_vars` rebuilds `_has_any_provider_configured`'s set
    statically, and exits on any shape it can't read."""

    MAIN = textwrap.dedent("""
        def _has_any_provider_configured(*, strict_profile_scope=False):
            provider_env_vars = {
                "OPENROUTER_API_KEY",
                "OPENAI_BASE_URL",
            }
            for pconfig in PROVIDER_REGISTRY.values():
                pass
    """)
    AUTH = textwrap.dedent("""
        _REGISTRY_ROWS: Tuple[Any, ...] = (
            ProviderConfig("nous", "Nous", "oauth_device_code", inference_base_url="x"),
            ("deepseek", "DeepSeek", "https://x", ("DEEPSEEK_API_KEY",), "DEEPSEEK_BASE_URL"),
            ("bedrock", "AWS", "https://x", ("AWS_THING",), "BEDROCK_BASE_URL", "aws_sdk"),
        )
    """)
    PLUG = '_REGISTRY_PLUGIN_SKIP = frozenset({"openrouter", "custom"})\n'

    class DirSource(FakeSource):
        def __init__(self, files, dirs):
            super().__init__(files)
            self.dirs = dirs

        def listdir(self, relpath):
            return self.dirs.get(relpath, [])

    def _src(self, main=None, auth=None, plug=None, plugins=None):
        files = {cht.MAIN_PY: self.MAIN if main is None else main,
                 cht.AUTH_PY: self.AUTH if auth is None else auth,
                 cht.AUTH_PLUGIN_PY: self.PLUG if plug is None else plug}
        plugins = plugins or {}
        for name, text in plugins.items():
            files[f"plugins/model-providers/{name}/__init__.py"] = text
        return self.DirSource(files, {"plugins/model-providers": sorted(plugins)})

    def test_builtin_rows_and_literal_set(self):
        vars_, ids, warn = cht.parse_provider_env_vars(self._src())
        # aws_sdk rows are not counted; the literal set is.
        self.assertEqual(vars_, {"OPENROUTER_API_KEY", "OPENAI_BASE_URL", "DEEPSEEK_API_KEY"})
        self.assertEqual(ids, {"nous", "deepseek", "bedrock"})
        self.assertEqual(warn, set())

    def test_plugin_mirroring_rules(self):
        plugins = {
            "fireworks": 'p = ProviderProfile(name="fireworks", env_vars=("FIREWORKS_API_KEY", "FIREWORKS_BASE_URL"))\nregister_provider(p)\n',
            # Already a built-in row: never mirrored, even with new vars.
            "deepseek": 'p = ProviderProfile(name="deepseek", env_vars=("OTHER_KEY",))\nregister_provider(p)\n',
            # In _REGISTRY_PLUGIN_SKIP.
            "openrouter": 'p = ProviderProfile(name="openrouter", env_vars=("OR_ONLY",))\nregister_provider(p)\n',
            # Not api_key.
            "oauthy": 'p = P(name="oauthy", auth_type="oauth_external", env_vars=("OAUTHY_KEY",))\nregister_provider(p)\n',
            # Factory: reported, not guessed.
            "kimi": 'k = _kimi("kimi", (), ("KIMI_API_KEY",), "x")\nregister_provider(k)\n',
        }
        vars_, _, warn = cht.parse_provider_env_vars(self._src(plugins=plugins))
        self.assertIn("FIREWORKS_API_KEY", vars_)
        self.assertNotIn("FIREWORKS_BASE_URL", vars_)
        for absent in ("OTHER_KEY", "OR_ONLY", "OAUTHY_KEY"):
            self.assertNotIn(absent, vars_)
        self.assertEqual(warn, {"kimi"})

    def test_a_profile_with_only_url_vars_keeps_them(self):
        # `_api_key_env_fields`: `tuple(non-URL vars) or pp.env_vars`.
        plugins = {"urlonly": 'p = ProviderProfile(name="urlonly", env_vars=("URLONLY_BASE_URL",))\nregister_provider(p)\n'}
        vars_, _, _ = cht.parse_provider_env_vars(self._src(plugins=plugins))
        self.assertIn("URLONLY_BASE_URL", vars_)

    def _exits(self, **kw):
        with self.assertRaises(SystemExit):
            cht.parse_provider_env_vars(self._src(**kw))

    def test_renamed_literal_set_exits(self):
        self._exits(main=self.MAIN.replace("provider_env_vars", "provider_vars"))

    def test_missing_function_exits(self):
        self._exits(main="def something_else():\n    pass\n")

    def test_unknown_row_shape_exits(self):
        self._exits(auth="_REGISTRY_ROWS = (make_row('x'),)\n")

    def test_nonliteral_key_tuple_exits(self):
        self._exits(auth='_REGISTRY_ROWS = (("x", "X", "u", KEYS),)\n')

    def test_missing_skip_set_exits(self):
        self._exits(plug="SOMETHING = 1\n")

    def test_missing_file_exits(self):
        with self.assertRaises(SystemExit):
            cht.parse_provider_env_vars(FakeSource({cht.MAIN_PY: self.MAIN}))


class LaneSixCatchesDrift(unittest.TestCase):
    """End to end at the target tag: dropping a var Hermes counts, or adding
    one it doesn't, must FAIL the provider-env-vars lane."""

    def setUp(self):
        _require_target_checkout(self)
        self.real = cht.CREDENTIALS_SWIFT
        self.text = open(self.real).read()
        self.addCleanup(setattr, cht, "CREDENTIALS_SWIFT", self.real)

    def _run_with(self, text):
        tmp = tempfile.NamedTemporaryFile("w", suffix=".swift", delete=False)
        tmp.write(text)
        tmp.close()
        self.addCleanup(os.unlink, tmp.name)
        cht.CREDENTIALS_SWIFT = tmp.name
        out = StringIO()
        with redirect_stdout(out), redirect_stderr(StringIO()):
            with self.assertRaises(SystemExit) as ctx:
                cht.main([HERMES_CHECKOUT, "--tag", cht.HERMES_TARGET_TAG, "--allow-skip"])
        return ctx.exception.code, out.getvalue()

    def test_a_missing_var_fails(self):
        self.assertIn('"DEEPSEEK_API_KEY", ', self.text)
        code, out = self._run_with(self.text.replace('"DEEPSEEK_API_KEY", ', "", 1))
        self.assertEqual(code, 1, out)
        self.assertIn("[provider-env-vars] Hermes provider env vars missing", out)
        self.assertIn("DEEPSEEK_API_KEY", out)

    def test_a_missing_plugin_only_var_fails(self):
        # FIREWORKS_API_KEY comes only from the fireworks plugin mirror.
        self.assertIn('"FIREWORKS_API_KEY", ', self.text)
        code, out = self._run_with(self.text.replace('"FIREWORKS_API_KEY", ', "", 1))
        self.assertEqual(code, 1, out)
        self.assertIn("FIREWORKS_API_KEY", out)

    def test_an_extra_var_fails(self):
        code, out = self._run_with(self.text.replace(
            '"ACTUAL_API_KEY", ', '"ACTUAL_API_KEY", "GROQ_API_KEY", ', 1))
        self.assertEqual(code, 1, out)
        self.assertIn("[provider-env-vars] providerEnvVars entries", out)
        self.assertIn("GROQ_API_KEY", out)


class LaneSevenManifestReader(unittest.TestCase):
    """The YAML-subset reader lane 7 uses instead of PyYAML: every shape the
    manifests use reads exactly, and anything else exits instead of reading
    as an empty manifest."""

    def test_the_manifest_shapes_read_exactly(self):
        text = textwrap.dedent("""\
            # comment
            manifest_version: 1
            name: asana
            description: >-
              Tasks, projects,
              and goals.
            transport:
              type: http
              url: https://mcp.asana.com/v2/mcp  # trailing comment
            auth:
              type: oauth
              env:
                - name: ASANA_CLIENT_ID
                  prompt: "Client ID (a → b)"
                  secret: false
                - name: ASANA_CLIENT_SECRET
                  prompt: 'Client secret'
            tools:
              default_enabled:
                - one
                - two
            post_install: |
              line one

              line three
            """)
        m = cht.parse_manifest_yaml(text, "fixture")
        self.assertEqual(m["name"], "asana")
        self.assertEqual(m["manifest_version"], 1)
        self.assertEqual(m["description"], "Tasks, projects, and goals.")
        self.assertEqual(m["transport"], {"type": "http", "url": "https://mcp.asana.com/v2/mcp"})
        self.assertEqual(m["auth"]["env"], [
            {"name": "ASANA_CLIENT_ID", "prompt": "Client ID (a → b)", "secret": False},
            {"name": "ASANA_CLIENT_SECRET", "prompt": "Client secret"},
        ])
        self.assertEqual(m["tools"]["default_enabled"], ["one", "two"])
        self.assertEqual(m["post_install"], "line one\n\nline three\n")

    def test_a_quoted_scalar_with_a_comment_reads(self):
        m = cht.parse_manifest_yaml('url: "https://x/y"  # comment\nname: \'a # b\'\n', "fixture")
        self.assertEqual(m, {"url": "https://x/y", "name": "a # b"})

    def test_a_flow_collection_exits(self):
        with redirect_stderr(StringIO()), self.assertRaises(SystemExit):
            cht.parse_manifest_yaml("name: x\ntools:\n  default_enabled: [a, b]\n", "fixture")

    def test_a_line_it_cannot_read_exits(self):
        with redirect_stderr(StringIO()), self.assertRaises(SystemExit):
            cht.parse_manifest_yaml("name: x\n? complex key\n", "fixture")

    def test_every_manifest_at_the_last_catalog_tag_matches_pyyaml(self):
        _require_target_checkout(self, LAST_CATALOG_TAG)
        try:
            import yaml
        except ImportError:
            self.skipTest("PyYAML not installed; the cross-check needs it")
        src = cht.HermesSource(HERMES_CHECKOUT, LAST_CATALOG_TAG)
        dirs = src.listdir(cht.OPTIONAL_MCPS_DIR)
        self.assertGreater(len(dirs), 60)
        for d in dirs:
            text = src.read(f"{cht.OPTIONAL_MCPS_DIR}/{d}/manifest.yaml")
            if text is None:
                continue
            self.assertEqual(cht.parse_manifest_yaml(text, d), yaml.safe_load(text), d)


class LaneSevenCatchesDrift(unittest.TestCase):
    """End to end at the last catalog tag: the pre-R18c roster (asana's retired
    /sse endpoint and no install prompts, the retired n8n bridge) FAILs, and
    so does a dropped tool name."""

    def setUp(self):
        _require_target_checkout(self, LAST_CATALOG_TAG)
        self.real = cht.MCP_CATALOG_SWIFT
        self.text = open(self.real).read()
        self.addCleanup(setattr, cht, "MCP_CATALOG_SWIFT", self.real)

    def _run_with(self, text):
        tmp = tempfile.NamedTemporaryFile("w", suffix=".swift", delete=False)
        tmp.write(text)
        tmp.close()
        self.addCleanup(os.unlink, tmp.name)
        cht.MCP_CATALOG_SWIFT = tmp.name
        out = StringIO()
        with redirect_stdout(out), redirect_stderr(StringIO()):
            try:
                cht.main([HERMES_CHECKOUT, "--tag", LAST_CATALOG_TAG, "--allow-skip"])
                code = 0
            except SystemExit as exc:
                code = exc.code
        return code, out.getvalue()

    def test_the_current_roster_passes(self):
        code, out = self._run_with(self.text)
        self.assertEqual(code, 0, out)
        self.assertNotIn("[mcp-catalog]", out)

    def test_the_old_asana_entry_fails(self):
        old = self.text.replace('url: "https://mcp.asana.com/v2/mcp",', 'url: "https://mcp.asana.com/sse",', 1)
        self.assertNotEqual(old, self.text)
        code, out = self._run_with(old)
        self.assertEqual(code, 1, out)
        self.assertIn("'asana' url", out)

    def test_a_missing_install_prompt_fails(self):
        old = self.text.replace('.init(name: "ASANA_CLIENT_SECRET", prompt: "Asana MCP app Client secret"),', "", 1)
        self.assertNotEqual(old, self.text)
        code, out = self._run_with(old)
        self.assertEqual(code, 1, out)
        self.assertIn("'asana' env", out)

    def test_the_retired_n8n_bridge_fails(self):
        old = self.text.replace('name: "n8n-official",', 'name: "n8n",', 1)
        code, out = self._run_with(old)
        self.assertEqual(code, 1, out)
        self.assertIn("missing from OptionalMCPCatalog.entries: n8n-official", out)
        self.assertIn("not in Hermes's catalog: n8n", out)

    def test_a_wrong_secret_flag_fails(self):
        old = self.text.replace('prompt: "Asana MCP app Client secret"),',
                                'prompt: "Asana MCP app Client secret", isSecret: false),', 1)
        self.assertNotEqual(old, self.text)
        code, out = self._run_with(old)
        self.assertEqual(code, 1, out)
        self.assertIn("'asana' env", out)

    def test_a_secret_before_a_plain_prompt_fails(self):
        manifest = {"auth": {"type": "oauth", "env": [
            {"name": "TOKEN"}, {"name": "URL", "secret": False}]}}
        self.assertEqual(cht.manifest_fields(manifest)["env"], ["TOKEN", "URL:plain"])

    def test_a_dropped_tool_fails(self):
        old = self.text.replace('"list_tables", "list_views", "query"', '"list_tables", "query"', 1)
        self.assertNotEqual(old, self.text)
        code, out = self._run_with(old)
        self.assertEqual(code, 1, out)
        self.assertIn("'motherduck' default_enabled", out)


class LaneEightRoutableProviders(unittest.TestCase):
    """`parse_routable_providers` rebuilds the names Hermes's runtime resolver
    accepts, statically, and exits on any table shape it can't read."""

    AUTH = textwrap.dedent("""
        _REGISTRY_ROWS: Tuple[Any, ...] = (
            ProviderConfig("nous", "Nous", "oauth_device_code", inference_base_url="x"),
            ("deepseek", "DeepSeek", "https://x", ("DEEPSEEK_API_KEY",), "DEEPSEEK_BASE_URL"),
        )
        _PROVIDER_ALIASES: Dict[str, str] = {
            "deep-seek": "deepseek", "ollama": "custom", "or2": "openrouter", "ghost": "nowhere"}
    """)
    PLUG = '_REGISTRY_PLUGIN_SKIP = frozenset({"openrouter", "custom", "zai"})\n'
    RP = '_VERTEX_NAMES = ("vertex", "google-vertex")\n'
    RPC = '_DIRECT_API_BASE_URLS: Dict[str, str] = {"openai": "https://api.openai.com/v1"}\n'

    def _src(self, auth=None, plug=None, rp=None, rpc=None, plugins=None):
        files = {cht.AUTH_PY: self.AUTH if auth is None else auth,
                 cht.AUTH_PLUGIN_PY: self.PLUG if plug is None else plug,
                 cht.RUNTIME_PROVIDER_PY: self.RP if rp is None else rp,
                 cht.RUNTIME_PROVIDER_CUSTOM_PY: self.RPC if rpc is None else rpc}
        plugins = plugins or {}
        for name, text in plugins.items():
            files[f"plugins/model-providers/{name}/__init__.py"] = text
        return LaneSixProviderEnvVars.DirSource(files, {"plugins/model-providers": sorted(plugins)})

    def test_resolution_rules(self):
        plugins = {
            # Mirrored plugin: its name AND aliases become registry keys.
            "fireworks": 'p = ProviderProfile(name="fireworks", aliases=("fw",), env_vars=("FW_KEY",))\nregister_provider(p)\n',
            # api_key plugin with no env vars: never registered, alias dangles.
            "nokey": 'p = ProviderProfile(name="nokey", aliases=("nk",))\nregister_provider(p)\n',
            # Built-in name: not re-registered, but its alias still resolves.
            "deepseek": 'p = ProviderProfile(name="deepseek", aliases=("ds",), env_vars=("X",))\nregister_provider(p)\n',
            # Skip set: not registered, alias lands on nothing routable.
            "zai": 'p = ProviderProfile(name="zai", aliases=("glm",), env_vars=("Z",))\nregister_provider(p)\n',
            # OAuth plugin: registered without env vars.
            "oauthy": 'p = P(name="oauthy", auth_type="oauth_external")\nregister_provider(p)\n',
            "kimi": 'k = _kimi("kimi", (), ("KIMI_API_KEY",), "x")\nregister_provider(k)\n',
        }
        ids, warn = cht.parse_routable_providers(self._src(plugins=plugins), {"nous", "deepseek"})
        for ok in ("nous", "deepseek", "deep-seek", "ollama", "or2", "openrouter", "custom",
                   "auto", "moa", "vertex", "google-vertex", "openai",
                   "fireworks", "fw", "ds", "oauthy"):
            self.assertIn(ok, ids)
        for bad in ("ghost", "nokey", "nk", "zai", "glm", "mistral"):
            self.assertNotIn(bad, ids)
        self.assertEqual(warn, {"kimi"})

    def _exits(self, **kw):
        with self.assertRaises(SystemExit):
            cht.parse_routable_providers(self._src(**kw), {"nous"})

    def test_reshaped_alias_table_exits(self):
        self._exits(auth="_PROVIDER_ALIASES = dict(ALIAS_ROWS)\n")

    def test_missing_vertex_names_exits(self):
        self._exits(rp="SOMETHING = 1\n")

    def test_missing_direct_api_table_exits(self):
        self._exits(rpc="SOMETHING = 1\n")

    def test_missing_file_exits(self):
        with self.assertRaises(SystemExit):
            cht.parse_routable_providers(FakeSource({cht.AUTH_PY: self.AUTH}), {"nous"})


class InlineRegistrationIsRead(unittest.TestCase):
    """Lanes 4, 6 and 8 read a profile constructed inline in the
    `register_provider(...)` call (lmstudio / solstice / tencent-tokenhub
    at v0.22.5) exactly like a module-level binding, instead of WARN-skipping
    the plugin; a positional factory (kimi-coding) is still reported."""

    PLUGINS = {
        "inlinekey": 'register_provider(KeyProfile(\n'
                     '    name="inlinekey", aliases=("ik",), env_vars=("INLINE_API_KEY", "INLINE_BASE_URL"),\n'
                     '))\n',
        "inlineoauth": 'register_provider(OAuthProfile(\n'
                       '    name="inlineoauth", aliases=("io",), auth_type="oauth_external", hidden=True,\n'
                       '))\n',
        "attrinline": 'ctx.register_provider(P(name="attrinline", env_vars=("ATTR_KEY",)))\n',
        "kimi": 'register_provider(_kimi("kimi", (), ("KIMI_API_KEY",), "x"))\n',
    }

    def _src6(self):
        return LaneSixProviderEnvVars()._src(plugins=self.PLUGINS)

    def test_lane_four_reads_inline_names(self):
        ids, skipped = cht.parse_plugin_providers(self._src6())
        self.assertEqual(sorted(ids), ["attrinline", "inlinekey"])  # oauth_external is skipped
        self.assertEqual(skipped, {"kimi"})

    def test_lane_six_reads_inline_env_vars(self):
        vars_, _, warn = cht.parse_provider_env_vars(self._src6())
        self.assertIn("INLINE_API_KEY", vars_)
        self.assertIn("ATTR_KEY", vars_)
        self.assertNotIn("INLINE_BASE_URL", vars_)
        self.assertEqual(warn, {"kimi"})

    def test_lane_eight_reads_inline_names_and_aliases(self):
        src = LaneEightRoutableProviders()._src(plugins=self.PLUGINS)
        ids, warn = cht.parse_routable_providers(src, {"nous", "deepseek"})
        for ok in ("inlinekey", "ik", "inlineoauth", "io", "attrinline"):
            self.assertIn(ok, ids)
        self.assertNotIn("kimi", ids)
        self.assertEqual(warn, {"kimi"})


class SiblingModuleProfilesAreRead(unittest.TestCase):
    """v0.23.5 merged gemini + solstice into `plugins/model-providers/google/`:
    `__init__.py` only imports the profiles from sibling modules and registers
    them by name. Lanes 4, 6 and 8 must read the literals off the sibling."""

    INIT = ("from .api_key import gemini\nregister_provider(gemini)\n"
            "from .account import solstice\nregister_provider(solstice)\n"
            "from .missing import ghost\nregister_provider(ghost)\n")
    FILES = {
        "plugins/model-providers/google/__init__.py": INIT,
        "plugins/model-providers/google/api_key.py":
            'gemini = ProviderProfile(name="gemini", aliases=("google",),\n'
            '    env_vars=("GOOGLE_API_KEY", "GEMINI_API_KEY"))\n',
        "plugins/model-providers/google/account.py":
            'solstice = P(name="solstice", aliases=("solstice-oauth",), auth_type="oauth_external")\n',
    }

    def _src(self, base):
        src = base._src(plugins={"google": self.INIT})
        src.files.update(self.FILES)
        return src

    def test_lane_four(self):
        ids, skipped = cht.parse_plugin_providers(self._src(LaneSixProviderEnvVars()))
        self.assertEqual(ids, ["gemini"])  # solstice is oauth_external
        self.assertEqual(skipped, {"google"})  # only the unreadable `ghost` import

    def test_lane_six(self):
        vars_, _, _ = cht.parse_provider_env_vars(self._src(LaneSixProviderEnvVars()))
        self.assertEqual({"GOOGLE_API_KEY", "GEMINI_API_KEY"} - vars_, set())

    def test_lane_eight(self):
        ids, _ = cht.parse_routable_providers(
            self._src(LaneEightRoutableProviders()), {"nous", "deepseek"})
        for ok in ("gemini", "google", "solstice", "solstice-oauth"):
            self.assertIn(ok, ids)


class PluginOwnAliasesCountForReachability(unittest.TestCase):
    """v0.23.5 moved `google -> gemini` onto the plugin profile's `aliases=`;
    models.dev carries `google`, so `gemini` must not be reported unreachable."""

    def _unreachable(self, registered, plugin_aliases, reachable):
        return cht.unreachable_plugin_providers(
            registered, plugin_aliases, set(), {}, {}, set(reachable))

    def test_declared_alias_in_catalog_is_reachable(self):
        self.assertEqual(
            self._unreachable(["gemini"], {"gemini": ["google", "google-gemini"]}, {"google"}),
            set())

    def test_no_reachable_spelling_is_reported(self):
        self.assertEqual(
            self._unreachable(["gemini", "lonely"], {"gemini": ["google"], "lonely": ["l"]}, {"google"}),
            {"lonely"})

    def test_parse_plugin_providers_fills_declared_aliases(self):
        out = {}
        src = LaneSixProviderEnvVars()._src(plugins={
            "g": 'p = P(name="gemini", aliases=("google", "gg"), env_vars=("K",))\nregister_provider(p)\n'})
        cht.parse_plugin_providers(src, out)
        self.assertEqual(out, {"gemini": ["google", "gg"]})


class LaneEightCatchesDrift(unittest.TestCase):
    """End to end at the target tag: a name Hermes routes missing from the
    Swift table, or one it rejects added to it, must FAIL lane 8."""

    def setUp(self):
        _require_target_checkout(self)
        self.real = cht.ROUTABLE_SWIFT
        self.text = open(self.real).read()
        self.addCleanup(setattr, cht, "ROUTABLE_SWIFT", self.real)

    def _run_with(self, text):
        tmp = tempfile.NamedTemporaryFile("w", suffix=".swift", delete=False)
        tmp.write(text)
        tmp.close()
        self.addCleanup(os.unlink, tmp.name)
        cht.ROUTABLE_SWIFT = tmp.name
        out = StringIO()
        with redirect_stdout(out), redirect_stderr(StringIO()):
            with self.assertRaises(SystemExit) as ctx:
                cht.main([HERMES_CHECKOUT, "--tag", cht.HERMES_TARGET_TAG, "--allow-skip"])
        return ctx.exception.code, out.getvalue()

    def test_a_missing_name_fails(self):
        self.assertIn('"moa", ', self.text)
        code, out = self._run_with(self.text.replace('"moa", ', "", 1))
        self.assertEqual(code, 1, out)
        self.assertIn("[routable-providers] provider names Hermes routes missing", out)
        self.assertIn("moa", out)

    def test_an_unroutable_name_fails(self):
        code, out = self._run_with(self.text.replace('"moa", ', '"moa", "mistral", ', 1))
        self.assertEqual(code, 1, out)
        self.assertIn("[routable-providers] HermesRoutableProviders.providerIDs entries", out)
        self.assertIn("mistral", out)


class LaneSevenCatalogRemoved(unittest.TestCase):
    """v1.0.0 deleted the catalog: with the dashboard tombstone and no
    `hermes mcp catalog`/`install` the lane is a checked REMOVED result, a
    returning verb FAILs, and a tag with neither manifests nor tombstone is
    still pre-catalog."""

    ROUTER = '@router.get("/api/mcp/catalog")\nasync def list_removed_catalog():\n    return {}\n'
    PARSER = 'mcp_sub.add_parser("add", help="Add")\nmcp_sub.add_parser("list")\n'

    def test_tombstone_without_verbs_is_removed(self):
        src = FakeSource({cht.MCP_WEB_ROUTER_PY: self.ROUTER, cht.MCP_PARSER_PY: self.PARSER})
        self.assertEqual(cht.mcp_catalog_removed(src), [])

    def test_a_returning_verb_is_a_problem(self):
        parser = self.PARSER + 'mcp_sub.add_parser("install", help="x")\n'
        src = FakeSource({cht.MCP_WEB_ROUTER_PY: self.ROUTER, cht.MCP_PARSER_PY: parser})
        problems = cht.mcp_catalog_removed(src)
        self.assertEqual(len(problems), 1)
        self.assertIn("`hermes mcp install`", problems[0])

    def test_no_tombstone_is_pre_catalog(self):
        self.assertIsNone(cht.mcp_catalog_removed(FakeSource({})))
        self.assertIsNone(cht.mcp_catalog_removed(
            FakeSource({cht.MCP_WEB_ROUTER_PY: "async def list_mcp_catalog():\n    pass\n"})))

    def test_tombstone_without_a_parser_exits(self):
        with self.assertRaises(SystemExit):
            cht.mcp_catalog_removed(FakeSource({cht.MCP_WEB_ROUTER_PY: self.ROUTER}))

    def test_v1_0_0_counts_lane_seven_as_run(self):
        _require_target_checkout(self, "v1.0.0")
        out = StringIO()
        code = 0
        with redirect_stdout(out), redirect_stderr(StringIO()):
            try:
                cht.main([HERMES_CHECKOUT, "--tag", "v1.0.0", "--allow-skip"])
            except SystemExit as exc:
                code = exc.code
        self.assertEqual(code, 0, out.getvalue())
        self.assertIn("REMOVED [mcp-catalog]", out.getvalue())
        self.assertNotIn("SKIPPED lane 7", out.getvalue())


class LeftCorePluginGate(unittest.TestCase):
    """A provider that left core is plugin-gated only with the names its
    `LeftCoreFeature` row declares at the tag; no row, no gate."""

    ROWS = textwrap.dedent("""\
        from hermes_cli.left_core_migration.provider_use import _GOOGLE_PROVIDERS
        LEFT_CORE = (
            LeftCoreFeature(plugin="other", providers=("x",)),
            LeftCoreFeature(
                plugin="google", label="Google",
                secret_env=("HERMES_GOOGLE_OAUTH_ACCESS_TOKEN",),
                private_env=("GOOGLE_API_KEY", "GEMINI_API_KEY", "GEMINI_BASE_URL"),
                providers=_GOOGLE_PROVIDERS,
            ),
        )
        """)
    USE = '_GOOGLE_PROVIDERS = (\n    "gemini", "google",\n)\n_A = ("a",)\n_B = ("b",)\n'

    def _src(self, rows):
        return FakeSource({cht.LEFT_CORE_ROWS_PY: rows, cht.LEFT_CORE_PROVIDER_USE_PY: self.USE})

    def test_names_are_read_from_the_row(self):
        self.assertEqual(cht.left_core_row_names(self._src(self.ROWS), "google"), {
            "gemini", "google", "GOOGLE_API_KEY", "GEMINI_API_KEY", "GEMINI_BASE_URL",
            "HERMES_GOOGLE_OAUTH_ACCESS_TOKEN"})

    def test_a_concatenated_provider_tuple_resolves(self):
        rows = 'LeftCoreFeature(plugin="p", providers=_A + _B)\n'
        self.assertEqual(cht.left_core_row_names(self._src(rows), "p"), {"a", "b"})

    def test_no_row_means_still_core(self):
        self.assertIsNone(cht.left_core_row_names(self._src(self.ROWS), "absent"))
        self.assertIsNone(cht.left_core_row_names(FakeSource({}), "google"))

    def test_an_unreadable_row_exits(self):
        for rows in ('LeftCoreFeature(plugin="google", providers=_MISSING)\n',
                     'LeftCoreFeature(plugin="google", providers=make())\n',
                     'LeftCoreFeature(plugin="google")\n'):
            with self.assertRaises(SystemExit, msg=rows):
                cht.left_core_row_names(self._src(rows), "google")

    def test_gate_is_per_plugin_and_only_for_extras(self):
        cht.plugin_gated.clear()
        del cht.gated[:], cht.failures[:]
        self.addCleanup(cht.plugin_gated.clear)
        self.addCleanup(cht.gated.clear)
        self.addCleanup(cht.failures.clear)
        cht.plugin_gated.update({"gemini": "google", "copilot": "github-copilot"})
        ok = cht.check("lane", {"anthropic", "gemini", "copilot", "stale"}, {"anthropic"}, "m", "e")
        self.assertFalse(ok)
        self.assertEqual(cht.gated, [
            "[lane] plugin-gated (left core, `github-copilot` plugin): copilot",
            "[lane] plugin-gated (left core, `google` plugin): gemini"])
        self.assertEqual(cht.failures, ["[lane] e: stale"])

    def test_google_is_gated_at_v1_0_0_and_core_at_v0_23_6(self):
        _require_target_checkout(self, "v1.0.0")
        _require_target_checkout(self, LAST_CATALOG_TAG)
        at = {t: cht.left_core_row_names(cht.HermesSource(HERMES_CHECKOUT, t), "google")
              for t in ("v1.0.0", LAST_CATALOG_TAG)}
        self.assertIsNone(at[LAST_CATALOG_TAG])
        self.assertTrue({"gemini", "google", "google-ai-studio", "google-gemini", "solstice",
                         "solstice-oauth", "google-ai-ultra", "google-account",
                         "GEMINI_API_KEY", "GOOGLE_API_KEY"} <= at["v1.0.0"])

if __name__ == "__main__":
    unittest.main()
