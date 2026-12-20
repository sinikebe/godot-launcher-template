"""Tests for checks that used to pass on the very thing they were there to catch.

    ci/check_boot.sh            the boot of the project, which went by Godot's exit
                                status: 0 after a parse error or a bad preload (#71)
    ci/check_desktop_packs.sh   the one desktop content pack, published for Linux and
                                macOS too, compared with what those presets export (#62)
    addons/launcher/build_info.gd reads of the build stamp, which a game's committed
                                build_version.gd may predate (#59)
    script .uid files           which nothing required to be committed (#117)

The two scripts run against a stand-in for Godot that records how it was called and
prints, or exports, what a test tells it to. They prove what the scripts ASK for and
how they judge the result; that the real Godot 4.7 prints these lines and exits 0 was
checked when they were written, and is not something these can say.

    python3 -B -m unittest discover -s ci/tests -v
"""

from __future__ import annotations

import pathlib
import re
import shutil
import subprocess
import unittest

from test_release_dry_run import IS_TEMPLATE
from test_release_scripts import Sandbox

REPO = pathlib.Path(__file__).resolve().parent.parent.parent

# Prints what a test gives it, as a boot does. Asked to export a pack, it writes the
# bytes the test set for that preset, or fails when there are none.
FAKE_GODOT = """#!/usr/bin/env bash
{
  echo "args: $*"
  echo "home: $HOME"
  echo "xdg: $XDG_DATA_HOME $XDG_CONFIG_HOME $XDG_CACHE_HOME"
  echo "cwd: $PWD"
} >> "$FAKE_GODOT_LOG"
while (( $# > 0 )); do
  if [[ "$1" == --export-pack ]]; then
    [[ -f "$FAKE_GODOT_PACKS/$2" ]] || { echo "ERROR: Invalid export preset name: $2" >&2; exit 1; }
    cp "$FAKE_GODOT_PACKS/$2" "$3"
    exit "${FAKE_GODOT_EXIT:-0}"
  fi
  shift
done
cat "$FAKE_GODOT_OUTPUT" 2>/dev/null
cat "$FAKE_GODOT_STDERR" >&2 2>/dev/null
exit "${FAKE_GODOT_EXIT:-0}"
"""

FAKE_TIMEOUT = """#!/usr/bin/env bash
echo "timeout: $*" >> "$FAKE_GODOT_LOG"
if [[ -n "${FAKE_TIMEOUT_STATUS:-}" ]]; then exit "$FAKE_TIMEOUT_STATUS"; fi
shift 2
exec "$@"
"""

BANNER = "Godot Engine v4.7.stable.official.5b4e0cb0f - https://godotengine.org\n\n"


class FakeGodot(Sandbox):
    SCRIPTS = ()

    def setUp(self):
        super().setUp()
        base = pathlib.Path(self._dir.name)
        self.godot = self.bin / "godot"
        self.godot.write_text(FAKE_GODOT, encoding="utf-8")
        self.godot.chmod(0o755)
        self.godot_log = base / "godot.log"
        self.godot_output = base / "godot.out"
        self.godot_stderr = base / "godot.err"
        self.packs = base / "packs"
        self.packs.mkdir()

    def run_check(self, script, output="", stderr="", exit_code=0, godot=True, args=(), **env):
        self.godot_output.write_text(output, encoding="utf-8")
        self.godot_stderr.write_text(stderr, encoding="utf-8")
        base = {"FAKE_GODOT_LOG": str(self.godot_log), "FAKE_GODOT_OUTPUT": str(self.godot_output),
                "FAKE_GODOT_STDERR": str(self.godot_stderr), "FAKE_GODOT_EXIT": str(exit_code),
                "FAKE_GODOT_PACKS": str(self.packs)}
        if godot:
            base["GODOT"] = str(self.godot)
        base.update(env)
        return subprocess.run(["bash", str(self.root / "ci" / script), *args], cwd=self.root,
                              env=self.env(**base), capture_output=True, text=True)

    def calls(self, prefix="args: "):
        if not self.godot_log.exists():
            return []
        return [line for line in self.godot_log.read_text(encoding="utf-8").splitlines() if line.startswith(prefix)]


class CheckBoot(FakeGodot):
    """Godot exits 0 after each of these; the lines are the ones Godot 4.7 prints (#71)."""
    SCRIPTS = ("check_boot.sh",)

    def check(self, *args, **kwargs):
        return self.run_check("check_boot.sh", *args, **kwargs)

    def assert_fails(self, result):
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("::error::The project logged errors when it booted headless", result.stderr)

    def test_a_clean_boot_passes_and_is_the_main_scene_headless_for_a_short_run(self):
        result = self.check(BANNER)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.calls(), ["args: --headless --path . --quit-after 120"])
        self.assertEqual(self.calls("cwd: "), ["cwd: %s" % self.root.resolve()])
        self.assertIn("booted without logging an error", result.stdout)

    def test_a_parse_error_in_the_main_scenes_script_fails_though_godot_exits_0(self):
        self.assert_fails(self.check(BANNER, stderr=(
            'SCRIPT ERROR: Parse Error: Expected closing ")" after call arguments.\n'
            "          at: GDScript::reload (res://addons/launcher/launcher.gd:12)\n"
            'ERROR: Failed to load script "res://addons/launcher/launcher.gd" with error "Parse error".\n'
            "   at: load (modules/gdscript/gdscript.cpp:2907)\n")))

    def test_a_preload_of_a_missing_file_in_the_first_autoload_fails(self):
        self.assert_fails(self.check(BANNER, stderr=(
            'SCRIPT ERROR: Parse Error: Preload file "res://addons/launcher/no_such_file.gd" does not exist.\n'
            "          at: GDScript::reload (res://addons/launcher/build_info.gd:14)\n")))

    def test_a_build_stamp_the_launcher_no_longer_fits_fails(self):
        # #59: what a game's committed build_version.gd gave after a sync.
        self.assert_fails(self.check(BANNER, stderr=(
            'SCRIPT ERROR: Parse Error: Cannot find member "RELEASE_BRANCH" in base "res://build_version.gd".\n')))

    def test_an_error_line_alone_fails_as_a_scene_naming_a_missing_file_logs_nothing_else(self):
        self.assert_fails(self.check(BANNER, stderr=(
            "ERROR: Cannot open file 'res://missing.png'.\n   at: load (core/io/resource_loader.cpp:1)\n")))

    def test_a_shader_error_fails(self):
        self.assert_fails(self.check(BANNER, stderr="SHADER ERROR: Unknown identifier in expression: 'colour'.\n"))

    def test_the_output_is_shown_so_the_error_can_be_read_in_the_log(self):
        result = self.check(BANNER, stderr="SCRIPT ERROR: Parse Error: Expected parameter name.\n")
        self.assertIn("SCRIPT ERROR: Parse Error: Expected parameter name.", result.stdout)

    def test_warnings_and_a_games_own_prints_are_not_errors(self):
        result = self.check(BANNER + "ERROR handling is on\nloaded: no ERROR: here\n", stderr=(
            "WARNING: [Launcher] no update_repo set\n     at: push_warning (core/variant/variant_utility.cpp:1034)\n"
            "SCRIPT WARNING: unused variable\n"))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_what_godot_reports_leaving_behind_as_it_exits_is_not_counted(self):
        result = self.check(BANNER, stderr=(
            "ERROR: 2 resources still in use at exit (run with --verbose for details).\n   at: clear (core/io/resource.cpp:1)\n"
            "ERROR: 1 RID allocations of type 'N10RendererRD12MeshStorage4MeshE' were leaked at exit.\n"
            "ERROR: Pages in use exist at exit in PagedAllocator: N7Variant5Pools11BucketLargeE\n"))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("Not counted", result.stdout)

    def test_a_leak_report_does_not_hide_a_real_error_beside_it(self):
        self.assert_fails(self.check(BANNER, stderr=(
            "SCRIPT ERROR: Invalid call. Nonexistent function 'read_state' in base 'Nil'.\n"
            "ERROR: 2 resources still in use at exit (run with --verbose for details).\n")))

    # -- BOOT_IGNORE --------------------------------------------------------
    GDEXTENSION = ("ERROR: No GDExtension library found for current OS and architecture (linux.x86_64) in "
                   "configuration file: res://addons/steam/steam.gdextension\n   at: open_library (core/extension/gdextension.cpp:1)\n")

    def test_an_error_only_the_ci_machine_has_fails_unless_the_game_says_to_leave_it_out(self):
        self.assert_fails(self.check(BANNER, stderr=self.GDEXTENSION))
        self.assert_fails(self.check(BANNER, stderr=self.GDEXTENSION, BOOT_IGNORE=""))
        result = self.check(BANNER, stderr=self.GDEXTENSION, BOOT_IGNORE="No GDExtension library found for current OS")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("Not counted, as BOOT_IGNORE matches them:\nERROR: No GDExtension library found", result.stdout)
        self.assertNotIn("left behind as Godot exited", result.stdout)

    def test_what_boot_ignore_does_not_match_still_fails(self):
        result = self.check(BANNER, stderr=self.GDEXTENSION + "SCRIPT ERROR: Parse Error: Expected parameter name.\n",
                            BOOT_IGNORE="No GDExtension library|res://addons/steam/")
        self.assert_fails(result)
        self.assertIn("Not counted, as BOOT_IGNORE matches them:", result.stdout)

    def test_boot_ignore_is_an_extended_regular_expression(self):
        result = self.check(BANNER, stderr=self.GDEXTENSION, BOOT_IGNORE=r"^ERROR: No GDExtension library .* \((linux|macos)\.")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_a_boot_ignore_grep_cannot_read_fails_instead_of_leaving_everything_out(self):
        result = self.check(BANNER, stderr="SCRIPT ERROR: Parse Error: Expected parameter name.\n", BOOT_IGNORE="steam(")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("BOOT_IGNORE is not an extended regular expression", result.stderr)

    PARSE_ERROR = "SCRIPT ERROR: Parse Error: Expected parameter name.\n"

    def test_a_boot_ignore_that_would_match_every_line_is_refused_and_not_obeyed(self):
        # grep takes a newline as "or", and an empty expression matches everything:
        # each of these left a parse error out, and the step passed.
        for everything in ("GDExtension|", "|GDExtension", ".*", "x*", "GDExtension\n\nsteam", "()"):
            with self.subTest(BOOT_IGNORE=everything):
                result = self.check(BANNER, stderr=self.PARSE_ERROR, BOOT_IGNORE=everything)
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                self.assertIn("::error::BOOT_IGNORE matches an empty line", result.stderr)
                self.assertNotIn("booted without logging an error", result.stdout)

    def test_the_newline_a_yaml_block_ends_with_does_not_switch_the_check_off(self):
        for ending in ("\n", "\n\n", "\r\n"):
            with self.subTest(ending=ending):
                # It still fails on what it does not match, and still leaves out what it does.
                self.assert_fails(self.check(BANNER, stderr=self.GDEXTENSION + self.PARSE_ERROR,
                                             BOOT_IGNORE="GDExtension" + ending))
                result = self.check(BANNER, stderr=self.GDEXTENSION, BOOT_IGNORE="GDExtension" + ending)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        # Nothing but the newline is nothing set.
        self.assert_fails(self.check(BANNER, stderr=self.PARSE_ERROR, BOOT_IGNORE="\n"))

    def test_several_expressions_one_a_line_are_each_applied(self):
        result = self.check(BANNER, stderr=self.GDEXTENSION + "ERROR: no display\n", BOOT_IGNORE="GDExtension\nno display\n")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assert_fails(self.check(BANNER, stderr=self.GDEXTENSION + self.PARSE_ERROR, BOOT_IGNORE="GDExtension\nno display"))

    def test_a_boot_ignore_that_begins_with_a_dash_is_an_expression_and_not_an_option(self):
        result = self.check(BANNER, stderr="ERROR: -v is not supported here\n", BOOT_IGNORE="-v is not supported")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_a_boot_godot_itself_gives_up_on_fails(self):
        result = self.check(BANNER, exit_code=1)
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("Godot exited with status 1", result.stderr)

    def test_user_data_starts_empty_in_a_scratch_home(self):
        self.check(BANNER)
        home = self.calls("home: ")[0][len("home: "):]
        self.assertNotEqual(home, str(self.home))
        self.assertEqual(self.calls("xdg: "), ["xdg: %s/data %s/config %s/cache" % (home, home, home)])
        self.assertFalse(pathlib.Path(home).exists(), "the scratch home was left behind")

    def test_a_boot_that_never_ends_is_stopped_and_fails(self):
        fake = self.bin / "timeout"
        fake.write_text(FAKE_TIMEOUT, encoding="utf-8")
        fake.chmod(0o755)
        result = self.check(BANNER, BOOT_TIMEOUT="45")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.calls("timeout: "),
                         ["timeout: --kill-after=10 45 %s --headless --path . --quit-after 120" % self.godot])
        for status in ("124", "137"):
            with self.subTest(status=status):
                result = self.check(BANNER, FAKE_TIMEOUT_STATUS=status)
                self.assertEqual(result.returncode, 1, result.stdout)
                self.assertIn("still running after 120 seconds", result.stderr)

    def test_a_missing_godot_says_so_instead_of_passing(self):
        result = self.check(godot=False)
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("Godot is not at", result.stderr)

    @unittest.skipUnless(IS_TEMPLATE, "a game's ci.yml is its own, and copying it across is its choice")
    def test_the_templates_ci_boots_through_it_and_nowhere_goes_by_the_exit_status_alone(self):
        text = (REPO / ".github" / "workflows" / "ci.yml").read_text(encoding="utf-8")
        self.assertIn("run: bash ci/check_boot.sh", text)
        self.assertLess(text.index("name: Import project"), text.index("run: bash ci/check_boot.sh"),
                        "the project is booted before it is imported")
        for workflow in sorted((REPO / ".github" / "workflows").glob("*.y*ml")):
            code = "\n".join(line.split(" #")[0] for line in workflow.read_text(encoding="utf-8").splitlines()
                             if not line.lstrip().startswith("#"))
            self.assertNotIn("--quit-after", code, "%s boots the project itself: Godot exits 0 after a script "
                             "error, so run ci/check_boot.sh, which reads the output" % workflow.name)


PRESETS = """[preset.0]

name="Android"
platform="Android"
custom_features=""
encrypt_pck=false

[preset.1]

name="Windows Desktop"
platform="Windows Desktop"
custom_features=""
encrypt_pck=false
"""


def preset(name, index=2):
    return '\n[preset.%d]\n\nname="%s"\nplatform="%s"\ncustom_features=""\nencrypt_pck=false\n' % (index, name, name)


class CheckDesktopPacks(FakeGodot):
    """One desktop pack is published for Windows, Linux and macOS (#62)."""
    SCRIPTS = ("check_desktop_packs.sh",)

    def setUp(self):
        super().setUp()
        self.desktop = self.root / "build" / "content" / "content-desktop.pck"
        self.desktop.parent.mkdir(parents=True)
        self.desktop.write_bytes(b"GDPC desktop")

    def check(self, presets, packs=None, **kwargs):
        (self.root / "export_presets.cfg").write_text(presets, encoding="utf-8")
        for name, data in (packs or {}).items():
            (self.packs / name).write_bytes(data)
        return self.run_check("check_desktop_packs.sh", **kwargs)

    def exported(self):
        return [line.split("--export-pack ")[1].rsplit(" ", 1)[0] for line in self.calls() if "--export-pack" in line]

    def test_with_neither_preset_nothing_extra_is_exported(self):
        result = self.check(PRESETS)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.calls(), [])

    def test_presets_that_export_the_same_bytes_pass(self):
        result = self.check(PRESETS + preset("Linux") + preset("macOS", 3),
                            {"Linux": b"GDPC desktop", "macOS": b"GDPC desktop"})
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.exported(), ["Linux", "macOS"])
        self.assertTrue(all(line.startswith("args: --headless --path . --export-pack ") for line in self.calls()))

    def test_a_macos_preset_that_exports_another_pack_fails_and_is_named(self):
        result = self.check(PRESETS + preset("Linux") + preset("macOS", 3),
                            {"Linux": b"GDPC desktop", "macOS": b"GDPC etc2 astc"})
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn('::error::The "macOS" preset exports a different content pack from "Windows Desktop"', result.stderr)
        self.assertNotIn('The "Linux" preset exports a different', result.stderr)
        # What decides a macOS preset's pack on Godot 4.7: its texture_format/*
        # options change nothing, so advice to align them could not work.
        self.assertIn('Set its binary_format/architecture to "universal" or "x86_64"', result.stderr)
        self.assertNotIn("texture_format", result.stderr)

    def test_a_linux_preset_that_exports_another_pack_fails_and_is_named(self):
        result = self.check(PRESETS + preset("Linux"), {"Linux": b"GDPC steam_build"})
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn('::error::The "Linux" preset exports a different content pack', result.stderr)
        self.assertIn("the same texture_format/* options and custom_features", result.stderr)
        self.assertNotIn("binary_format/architecture", result.stderr)

    def test_a_macos_preset_alone_is_checked(self):
        result = self.check(PRESETS + preset("macOS"), {"macOS": b"GDPC other"})
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertEqual(self.exported(), ["macOS"])

    def test_a_preset_is_found_however_its_line_is_written(self):
        for line in ('name = "macOS"', 'name="macOS"\r'):
            with self.subTest(line=line):
                result = self.check(PRESETS + '\n[preset.2]\n\n%s\nplatform="macOS"\n' % line, {"macOS": b"GDPC other"})
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)

    def test_a_preset_of_another_name_is_not_this_ones_to_check(self):
        result = self.check(PRESETS + preset("macOS (App Store)") + preset("Linux ARM", 3))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.calls(), [])

    def test_a_pack_that_cannot_be_exported_fails(self):
        result = self.check(PRESETS + preset("macOS"))
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn('The "macOS" preset\'s content pack could not be exported', result.stderr)

    def test_with_encryption_on_nothing_can_be_compared_and_it_says_so(self):
        result = self.check(PRESETS.replace("encrypt_pck=false", "encrypt_pck=true") + preset("macOS"),
                            {"macOS": b"GDPC other"})
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("::notice::PCK encryption is on", result.stdout)
        self.assertEqual(self.calls(), [])

    def test_no_desktop_pack_to_compare_with_fails(self):
        self.desktop.unlink()
        result = self.check(PRESETS + preset("Linux"), {"Linux": b"GDPC desktop"})
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("There is no desktop content pack", result.stderr)

    def test_nothing_is_left_in_the_project(self):
        self.check(PRESETS + preset("Linux"), {"Linux": b"GDPC desktop"})
        self.assertEqual(sorted(p.name for p in self.desktop.parent.iterdir()), ["content-desktop.pck"])

    @unittest.skipUnless(IS_TEMPLATE, "a game's ci.yml is its own, and copying it across is its choice")
    def test_the_templates_ci_runs_it_on_the_pack_it_has_just_exported(self):
        text = (REPO / ".github" / "workflows" / "ci.yml").read_text(encoding="utf-8")
        step = "run: bash ci/check_desktop_packs.sh build/content/content-desktop.pck"
        self.assertIn(step, text)
        self.assertLess(text.index('--export-pack "Windows Desktop" build/content/content-desktop.pck'), text.index(step))


class BuildStamp(unittest.TestCase):
    """The launcher fits a build_version.gd written before a stamp constant existed (#59).

    build_version.gd is at the game's project root, outside what a sync replaces, so
    the committed copy every local run uses is as old as the game. A direct read of
    a constant it lacks is a parse error in BuildInfo, the first autoload.
    """
    # What build_version.gd has held since the launcher became a template. Never
    # add to this: a constant introduced later is read by name, with a fallback.
    ALWAYS_THERE = {"BINARY_VERSION", "CONTENT_VERSION", "VERSION_NAME", "COMMIT", "BUILT_AT", "IS_CI_BUILD", "CHANGES"}

    def test_the_launcher_reads_directly_only_the_constants_every_copy_has(self):
        for script in sorted((REPO / "addons" / "launcher").rglob("*.gd")):
            code = "\n".join(line.split("#")[0] for line in script.read_text(encoding="utf-8").splitlines())
            if not re.search(r"\bBuildVersion\s*:?=\s*preload\(", code):
                continue
            later = sorted(set(re.findall(r"(?<![\w.\"'])BuildVersion\s*\.\s*([A-Z][A-Z0-9_]*)\b", code)) - self.ALWAYS_THERE)
            self.assertEqual(later, [], "%s reads these directly from build_version.gd, and a game's committed copy "
                             "from before they existed has none: read each by name, with a fallback, as "
                             "BuildInfo reads RELEASE_BRANCH" % script.name)

    def test_the_scan_sees_the_read_this_was_written_for(self):
        code = "\trelease_branch = BuildVersion.RELEASE_BRANCH\n"
        self.assertEqual(re.findall(r"(?<![\w.\"'])BuildVersion\s*\.\s*([A-Z][A-Z0-9_]*)\b", code), ["RELEASE_BRANCH"])


class ScriptUids(unittest.TestCase):
    """Every script Godot gives a .uid has it committed (#117).

    Godot writes <file>.uid beside each .gd, .gdshader and .gdshaderinc on import, and it is meant
    to be committed. addons/launcher/ and ci/ are synced wholesale, so a script that
    lands without one makes every game mint its own, with a different value, which
    the next sync deletes: launcher_version.gd went that way (#32, #49). The import
    exits 0 either way, and nothing looked at what it had written.
    """

    def setUp(self):
        # The template's own tree: a game may keep files of its own untracked, and
        # cannot change what the sync brings.
        if not IS_TEMPLATE:
            self.skipTest("checks the template's own tree")
        if shutil.which("git") is None:
            self.skipTest("needs git")
        listed = subprocess.run(["git", "ls-files", "-z"], cwd=REPO, capture_output=True, text=True)
        if listed.returncode != 0:
            self.skipTest("not a git checkout")
        self.tracked = set(filter(None, listed.stdout.split("\0")))

    def ignored_by_godot(self, name):
        """In a folder Godot does not scan: one holding .gdignore, or named with a leading dot."""
        parents = pathlib.PurePosixPath(name).parents
        return any(parent.name.startswith(".") or (parent / ".gdignore").as_posix() in self.tracked
                   or (REPO / parent / ".gdignore").exists() for parent in parents if parent.name)

    # What Godot 4.7's import writes a .uid beside. A shader include is one of them.
    WITH_UID = (".gd", ".gdshader", ".gdshaderinc")

    def missing_uids(self, tracked):
        return [name for name in sorted(tracked)
                if name.endswith(self.WITH_UID) and not self.ignored_by_godot(name) and name + ".uid" not in tracked]

    def test_a_script_a_shader_and_a_shader_include_without_one_are_each_caught(self):
        for name in ("addons/launcher/new_thing.gd", "addons/launcher/shaders/new.gdshader",
                     "addons/launcher/shaders/util.gdshaderinc"):
            with self.subTest(name=name):
                self.assertEqual(self.missing_uids(self.tracked | {name}), [name])
                self.assertEqual(self.missing_uids(self.tracked | {name, name + ".uid"}), [])

    def test_every_tracked_script_has_its_uid_tracked(self):
        self.assertTrue([name for name in self.tracked if name.endswith(self.WITH_UID)])
        self.assertEqual(self.missing_uids(self.tracked), [],
                         "these have no .uid committed beside them; open the project in Godot, or run "
                         "godot --headless --path . --import, and commit the .uid files it writes")

    def test_no_uid_is_left_behind_without_its_script(self):
        self.assertEqual([name for name in sorted(self.tracked)
                          if name.endswith(".uid") and name[:-len(".uid")] not in self.tracked], [])

    def test_a_folder_godot_ignores_is_not_held_to_it(self):
        self.assertTrue(self.ignored_by_godot("ci/tests/run_gd_tests.gd"))
        self.assertFalse(self.ignored_by_godot("addons/launcher/launcher.gd"))


if __name__ == "__main__":
    unittest.main()
