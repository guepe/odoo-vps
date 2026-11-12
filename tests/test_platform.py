"""Tests locaux du socle : vrai parseur Compose, aucun appel au daemon Docker."""

import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import tempfile
import unittest


REPO = Path(__file__).resolve().parents[1]
IMAGES = {
    "ODOO_IMAGE": "sha256:" + "1" * 64,
    "POSTGRES_IMAGE": "sha256:" + "2" * 64,
    "CADDY_IMAGE": "caddy@sha256:" + "3" * 64,
    "MARIADB_IMAGE": "mariadb@sha256:" + "4" * 64,
}


class PlatformTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="odoo-platform-")
        self.addCleanup(self.temp.cleanup)
        # Un chemin contenant des espaces teste aussi la lecture du .env.
        self.root = Path(self.temp.name).resolve() / "docker local"
        self.env = {
            key: value
            for key, value in os.environ.items()
            if key not in IMAGES
            and key not in {"PLATFORM_ROOT", "POSTGRES_DB", "POSTGRES_USER", "ODOO_DB"}
            and not key.startswith("COMPOSE_")
        }
        # Le parseur n'a besoin d'aucun moteur, même local, pour ces tests.
        self.env["DOCKER_HOST"] = "unix:///nonexistent-platform-test.sock"
        self.run_script("prepare-platform.sh")

    def run_script(self, name, *args, success=True):
        result = subprocess.run(
            ["bash", str(REPO / "scripts" / name), str(self.root), *args],
            env=self.env, text=True, capture_output=True, check=False,
        )
        if success:
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        else:
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        return result

    def provide_fixtures(self):
        with (self.root / ".env").open("a") as stream:
            for key, value in IMAGES.items():
                stream.write(f"{key}={value}\n")
        fixtures = {
            "secrets/odoo/postgres_password": "fixture-only-odoo",
            "secrets/odoo/odoo.conf": "[options]\nadmin_passwd = fixture-only-admin\n",
            "secrets/mariadb/root_password": "fixture-only-mariadb",
        }
        for relative, value in fixtures.items():
            path = self.root / relative
            path.write_text(value)
            path.chmod(0o600)

    def compose(self, project, env_file=None):
        result = subprocess.run(
            ["docker", "compose", "--env-file", str(env_file or self.root / ".env"),
             "--project-name", f"odoo-vps-{project}",
             "--file", str(REPO / "platform" / project / "compose.yaml"),
             "config", "--format", "json"],
            env=self.env, text=True, capture_output=True, check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(result.stdout)

    def test_prepare_is_idempotent_and_preserves_existing_files(self):
        self.provide_fixtures()
        (self.root / "caddy/Caddyfile").write_text("# custom\n")
        (self.root / "odoo/postgres/marker").write_text("existing-data")
        before = {path.relative_to(self.root): (path.read_bytes(), path.stat().st_mtime_ns)
                  for path in self.root.rglob("*") if path.is_file()}
        self.run_script("prepare-platform.sh")
        after = {path.relative_to(self.root): (path.read_bytes(), path.stat().st_mtime_ns)
                 for path in self.root.rglob("*") if path.is_file()}
        self.assertEqual(before, after)

    def test_prepare_does_not_generate_secrets(self):
        self.assertFalse(any(path.is_file() for path in (self.root / "secrets").rglob("*")))
        self.assertIn("ODOO_IMAGE=\n", (self.root / ".env").read_text())

    def test_secret_directories_are_private_including_existing_directories(self):
        for directory in [self.root / "secrets", self.root / "secrets/odoo"]:
            directory.chmod(0o755)
        self.run_script("prepare-platform.sh")
        for directory in [self.root / "secrets", *(self.root / "secrets").iterdir()]:
            self.assertEqual(stat.S_IMODE(directory.stat().st_mode), 0o700)

    def test_invalid_destinations_fail(self):
        for destination in ["relative/path", "/", str(self.root) + "'bad", str(self.root) + "$bad", str(self.root) + "\nbad"]:
            with self.subTest(destination=destination):
                result = subprocess.run(
                    ["bash", str(REPO / "scripts/prepare-platform.sh"), destination],
                    env=self.env, text=True, capture_output=True, check=False,
                )
                self.assertNotEqual(result.returncode, 0)

    def test_missing_secrets_prevent_validation(self):
        result = self.run_script("check-platform.sh", success=False)
        self.assertIn("fichier absent ou vide", result.stderr)

    def test_valid_configuration_needs_no_docker_daemon(self):
        self.provide_fixtures()
        result = self.run_script("check-platform.sh")
        self.assertIn("validation statique terminée", result.stdout)

    def test_mutable_image_is_rejected_including_environment_override(self):
        self.provide_fixtures()
        self.env["ODOO_IMAGE"] = "odoo:19.0"
        result = self.run_script("check-platform.sh", success=False)
        self.assertIn("référence d'image immuable", result.stderr)

    def test_missing_image_is_rejected(self):
        self.provide_fixtures()
        self.env["ODOO_IMAGE"] = ""
        self.run_script("check-platform.sh", success=False)

    def test_environment_cannot_redirect_validation_to_another_data_root(self):
        self.provide_fixtures()
        self.env["PLATFORM_ROOT"] = "/srv/docker"
        result = self.run_script("check-platform.sh", success=False)
        self.assertIn("PLATFORM_ROOT ne correspond pas", result.stderr)

    def test_prepare_preserves_dangling_configuration_symlinks(self):
        for relative in [".env", "caddy/Caddyfile"]:
            path = self.root / relative
            path.unlink()
            path.symlink_to(self.root / "absent-config")
        self.run_script("prepare-platform.sh")
        self.assertFalse((self.root / "absent-config").exists())
        self.assertTrue((self.root / ".env").is_symlink())

    def test_names_and_bind_paths_are_stable_after_moving_env_file(self):
        self.provide_fixtures()
        other = Path(self.temp.name) / "elsewhere"
        other.mkdir()
        moved_env = other / ".env"
        shutil.copyfile(self.root / ".env", moved_env)
        self.env["COMPOSE_PROJECT_NAME"] = "unexpected-project"
        for project in ["caddy", "odoo", "mariadb"]:
            with self.subTest(project=project):
                model = self.compose(project)
                self.assertEqual(model, self.compose(project, moved_env))
                self.assertEqual(model["name"], f"odoo-vps-{project}")
                for service in model["services"].values():
                    for mount in service.get("volumes", []):
                        self.assertTrue(Path(mount["source"]).is_relative_to(self.root))
                        self.assertFalse(mount["bind"]["create_host_path"])

    def test_migration_cannot_build_pull_or_update_odoo(self):
        self.provide_fixtures()
        services = self.compose("odoo")["services"]
        self.assertEqual(set(services), {"odoo", "postgres"})
        for service, image_key in [("odoo", "ODOO_IMAGE"), ("postgres", "POSTGRES_IMAGE")]:
            self.assertEqual(services[service]["image"], IMAGES[image_key])
            self.assertEqual(services[service]["pull_policy"], "never")
            self.assertNotIn("build", services[service])
            self.assertIsNone(services[service].get("command"))
            self.assertIsNone(services[service].get("entrypoint"))

    def test_databases_are_isolated_from_proxy_and_host_ports(self):
        self.provide_fixtures()
        odoo = self.compose("odoo")
        maria = self.compose("mariadb")
        caddy = self.compose("caddy")
        self.assertEqual(set(odoo["services"]["postgres"]["networks"]), {"database"})
        self.assertEqual(set(maria["services"]["mariadb"]["networks"]), {"database"})
        self.assertNotIn("ports", odoo["services"]["postgres"])
        self.assertNotIn("ports", maria["services"]["mariadb"])
        self.assertEqual(odoo["networks"]["proxy"], caddy["networks"]["proxy"])
        self.assertNotEqual(odoo["networks"]["database"]["name"], maria["networks"]["database"]["name"])
        for model in [odoo, maria, caddy]:
            self.assertTrue(all(network["external"] for network in model["networks"].values()))

    def test_compose_output_does_not_contain_secret_values(self):
        self.provide_fixtures()
        for project in ["caddy", "odoo", "mariadb"]:
            model = self.compose(project)
            self.assertNotIn("fixture-only", json.dumps(model))
        odoo = self.compose("odoo")
        self.assertEqual(odoo["services"]["odoo"]["environment"]["PASSWORD_FILE"],
                         "/run/secrets/postgres_password")


if __name__ == "__main__":
    unittest.main(verbosity=2)
