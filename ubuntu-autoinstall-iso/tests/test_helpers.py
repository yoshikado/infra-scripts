"""Unit tests for ubuntu-autoinstall-iso/lib/helpers.py and user-data.example.yaml."""

from __future__ import annotations

import pathlib
import sys
import tempfile
import unittest

import yaml

MODULE_DIR = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(MODULE_DIR / "lib"))

import helpers  # noqa: E402


VALID_USER_DATA = """\
#cloud-config
# Note: replace REPLACE_ME tokens in your local copy.
autoinstall:
  version: 1
  locale: en_US.UTF-8
  identity:
    hostname: ubuntu-server
    username: admin
    password: "$6$salt$hashedpasswordvalue"
  ssh:
    install-server: true
    allow-pw: false
    authorized-keys:
      - "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITestKey user@host"
"""


class ValidateUserDataTests(unittest.TestCase):
    def _write_temp(self, content: bytes) -> pathlib.Path:
        tmp = tempfile.NamedTemporaryFile(delete=False, suffix=".yaml")
        tmp.write(content)
        tmp.close()
        self.addCleanup(lambda: pathlib.Path(tmp.name).unlink(missing_ok=True))
        return pathlib.Path(tmp.name)

    def test_validate_valid_lf_and_crlf(self) -> None:
        lf_path = self._write_temp(VALID_USER_DATA.encode("utf-8"))
        crlf_path = self._write_temp(
            VALID_USER_DATA.replace("\n", "\r\n").encode("utf-8")
        )
        helpers.validate_user_data(str(lf_path))
        helpers.validate_user_data(str(crlf_path))

    def test_validate_missing_cloud_config_header(self) -> None:
        bad = VALID_USER_DATA.replace("#cloud-config\n", "")
        path = self._write_temp(bad.encode("utf-8"))
        with self.assertRaises(ValueError) as ctx:
            helpers.validate_user_data(str(path))
        self.assertIn("#cloud-config", str(ctx.exception))

    def test_validate_invalid_yaml(self) -> None:
        bad = "#cloud-config\nautoinstall:\n  version: [1, 2\n"
        path = self._write_temp(bad.encode("utf-8"))
        with self.assertRaises(ValueError):
            helpers.validate_user_data(str(path))

    def test_validate_missing_or_wrong_autoinstall_version(self) -> None:
        missing_root = self._write_temp(b"#cloud-config\npackages:\n  - curl\n")
        with self.assertRaises(ValueError):
            helpers.validate_user_data(str(missing_root))

        wrong_ver = self._write_temp(
            b"#cloud-config\nautoinstall:\n  version: 2\n"
        )
        with self.assertRaises(ValueError):
            helpers.validate_user_data(str(wrong_ver))

    def test_validate_rejects_active_placeholder_but_allows_comment(self) -> None:
        # Comment-only mention of REPLACE_ME is valid (already in VALID_USER_DATA)
        ok_path = self._write_temp(VALID_USER_DATA.encode("utf-8"))
        helpers.validate_user_data(str(ok_path))

        # Active nested list value containing REPLACE_ME must fail
        bad_key = VALID_USER_DATA.replace(
            "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITestKey user@host",
            "REPLACE_ME_SSH_PUBLIC_KEY",
        )
        bad_path = self._write_temp(bad_key.encode("utf-8"))
        with self.assertRaises(ValueError) as ctx:
            helpers.validate_user_data(str(bad_path))
        self.assertIn("REPLACE_ME", str(ctx.exception))

    def test_example_template_fails_unedited_and_passes_when_filled(self) -> None:
        example_path = MODULE_DIR / "user-data.example.yaml"
        self.assertTrue(example_path.is_file(), "user-data.example.yaml must exist")

        with self.assertRaises(ValueError) as ctx:
            helpers.validate_user_data(str(example_path))
        self.assertIn("REPLACE_ME", str(ctx.exception))

        raw = example_path.read_text(encoding="utf-8")
        filled = raw.replace(
            "REPLACE_ME_PASSWORD_HASH", "$6$salt$dummyhashvalue"
        ).replace(
            "REPLACE_ME_SSH_PUBLIC_KEY",
            "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITestKey user@host",
        )
        filled_path = self._write_temp(filled.encode("utf-8"))
        helpers.validate_user_data(str(filled_path))

        data = yaml.safe_load(filled)
        ai = data["autoinstall"]
        self.assertEqual(ai["version"], 1)
        self.assertEqual(
            ai["storage"]["layout"],
            {
                "name": "lvm",
                "sizing-policy": "all",
                "match": {"size": "smallest"},
            },
        )
        self.assertIs(ai["ssh"]["install-server"], True)
        self.assertIs(ai["ssh"]["allow-pw"], False)
        self.assertEqual(ai["shutdown"], "reboot")
        self.assertNotIn("`none`", raw)

    def test_validate_and_normalize_utf8_bom(self) -> None:
        bom_bytes = b"\xef\xbb\xbf" + VALID_USER_DATA.replace("\n", "\r\n").encode("utf-8")
        bom_path = self._write_temp(bom_bytes)
        helpers.validate_user_data(str(bom_path))
        with tempfile.TemporaryDirectory() as tmpdir:
            dst = pathlib.Path(tmpdir) / "clean.yaml"
            helpers.normalize_lf(str(bom_path), str(dst))
            out = dst.read_bytes()
            self.assertFalse(out.startswith(b"\xef\xbb\xbf"))
            self.assertNotIn(b"\r", out)
            self.assertTrue(out.startswith(b"#cloud-config\n"))


class PatchGrubCfgTests(unittest.TestCase):
    def test_patch_grub_with_existing_timeout_and_without(self) -> None:
        with_timeout = (
            "set timeout=30\n"
            "set default=1\n"
            'menuentry "Try or Install Ubuntu Server" {\n'
            "\tset gfxpayload=keep\n"
            "\tlinux\t/casper/vmlinuz  ---\n"
            "\tinitrd\t/casper/initrd\n"
            "}\n"
        )
        without_timeout = (
            'menuentry "Try or Install Ubuntu Server" {\n'
            "\tlinux\t/casper/vmlinuz  ---\n"
            "\tinitrd\t/casper/initrd\n"
            "}\n"
        )

        for sample in (with_timeout, without_timeout):
            patched = helpers.patch_grub_cfg(sample, 5)
            self.assertIn("set timeout=5\n", patched)
            self.assertNotIn("set timeout=30", patched)
            self.assertIn("set default=0\n", patched)
            self.assertNotIn("set default=1", patched)

            auto_idx = patched.index('menuentry "Autoinstall Ubuntu Server"')
            orig_idx = patched.index('menuentry "Try or Install Ubuntu Server"')
            self.assertLess(auto_idx, orig_idx)
            self.assertIn(
                "\tlinux /casper/vmlinuz quiet autoinstall ds=nocloud\\;s=/cdrom/nocloud/ ---\n",
                patched,
            )
            self.assertNotIn(r"\tlinux", patched)
            self.assertIn("\tinitrd /casper/initrd\n", patched)

    def test_patch_grub_rejects_missing_menuentry_or_negative_timeout(self) -> None:
        with self.assertRaises(ValueError):
            helpers.patch_grub_cfg("set timeout=10\n", 5)

        valid_cfg = 'menuentry "Ubuntu" {\n  linux /casper/vmlinuz ---\n}\n'
        with self.assertRaises(ValueError):
            helpers.patch_grub_cfg(valid_cfg, -1)


class ParseSha256SumsTests(unittest.TestCase):
    def test_parse_sha256sums_handles_standard_and_binary_marker(self) -> None:
        digest_a = "a" * 64
        digest_b = "b" * 64
        digest_c = "c" * 64
        sums = (
            f"{digest_a} *ubuntu-24.04.4-live-server-amd64.iso\n"
            f"{digest_b}  ubuntu-24.04.4-live-server-arm64.iso\n"
            f"{digest_c} *ubuntu-24.04.4-live-server-amd64.iso.zsync\n"
        )
        self.assertEqual(
            helpers.parse_sha256sums(sums, "ubuntu-24.04.4-live-server-amd64.iso"),
            digest_a,
        )
        self.assertEqual(
            helpers.parse_sha256sums(sums, "ubuntu-24.04.4-live-server-arm64.iso"),
            digest_b,
        )
        with self.assertRaises(ValueError):
            helpers.parse_sha256sums(sums, "ubuntu-26.04-live-server-amd64.iso")


class NormalizeLfTests(unittest.TestCase):
    def test_normalize_lf_strips_cr(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            src = pathlib.Path(tmpdir) / "in.yaml"
            dst = pathlib.Path(tmpdir) / "out.yaml"
            src.write_bytes(b"#cloud-config\r\nautoinstall:\r\n  version: 1\r\n")
            helpers.normalize_lf(str(src), str(dst))
            self.assertEqual(
                dst.read_bytes(),
                b"#cloud-config\nautoinstall:\n  version: 1\n",
            )


if __name__ == "__main__":
    unittest.main()
