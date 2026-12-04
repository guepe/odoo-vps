"""Tests locaux du socle : vrai parseur Compose, aucun appel au daemon Docker."""

import json
import os
from pathlib import Path
import re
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
    "COUCHDB_IMAGE": "couchdb@sha256:" + "7" * 64,
    "WORDPRESS_IMAGE": "wordpress@sha256:" + "5" * 64,
    "WORDPRESS_CLI_IMAGE": "wordpress@sha256:" + "6" * 64,
}

TS = r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ"
STEPS = ("preflight", "lock", "odoo", "wordpress", "couchdb", "base_files", "s3_copy", "local_purge")
S3_STATES = ("sent", "failed", "not_attempted", "not_configured")
# Grammaire des trois journaux écrits par les scripts. `set=[^\t]+` (et non un id AAAAMMJJTHHMMSSZ) est
# voulu : un échec précoce de restore-test écrit `set=?` quand le manifeste est illisible (SET_ID:-?), et
# la ligne reste un échec correctement formé ; les lecteurs, eux, exigent un id strict (jamais un succès avec `set=?`).
# Grammaire stricte des trois journaux à tabulations (clés et valeurs ASCII).
JOURNAL_GRAMMAR = {
    "backup-status.log": re.compile(
        rf"^{TS}\tset=[^\t]+\tresult=(ok|failed)\tstep=({'|'.join(STEPS)})\ts3=({'|'.join(S3_STATES)})$"),
    "restore-tests.log": re.compile(rf"^{TS}\tset=[^\t]+\tsource=[^\t]+\tresult=(ok|failed)\tduree=\d+s\t[^\t]*$"),
    "restore-runs.log": re.compile(rf"^{TS}\tset=[^\t]+\tcomponent=[^\t]+\tresult=(ok|failed)(\tduree=\d+s)?$"),
}


class PlatformCase(unittest.TestCase):
    """Racine temporaire préparée et outils communs, sans test."""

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

    CHECK_LOGS = True

    def tearDown(self):
        # Tout journal écrit par un script, dans n'importe quel scénario, respecte la grammaire.
        if not self.CHECK_LOGS:
            return
        for name, grammar in JOURNAL_GRAMMAR.items():
            path = self.root / "backups" / name
            if path.exists():
                for line in path.read_text(encoding="utf-8").splitlines():
                    self.assertRegex(line, grammar, f"{name} : {line!r}")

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


class PlatformTest(PlatformCase):
    """Socle : préparation, validation statique, modèles Odoo/MariaDB/Caddy."""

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

    @unittest.skipIf(os.geteuid() == 0, "root ignore les droits : le cas ne se produit pas")
    def test_unreadable_secret_directory_is_not_reported_as_missing(self):
        # Cas réel d'une reprise : secrets/ restaurés avec l'UID d'origine, illisibles pour l'opérateur.
        self.provide_fixtures()
        blocked = self.root / "secrets/odoo"
        blocked.chmod(0o000)
        self.addCleanup(blocked.chmod, 0o700)
        result = self.run_script("check-platform.sh", success=False)
        self.assertIn("illisible", result.stderr)
        self.assertIn(f"accès refusé à {blocked.resolve()}", result.stderr)
        self.assertNotIn("absent ou vide", result.stderr)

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

    def test_couchdb_is_private_behind_proxy_with_pinned_image(self):
        self.provide_fixtures()
        couch = self.compose("couchdb")
        service = couch["services"]["couchdb"]
        self.assertEqual(service["image"], IMAGES["COUCHDB_IMAGE"])
        self.assertEqual(service["pull_policy"], "never")
        # Publié sur l'hôte seulement, jamais sur toutes les interfaces.
        self.assertEqual([(port["host_ip"], port["target"]) for port in service["ports"]],
                         [("127.0.0.1", 5984)])
        self.assertEqual(set(service["networks"]), {"proxy"})
        self.assertTrue(couch["networks"]["proxy"]["external"])
        self.assertEqual(couch["networks"]["proxy"], self.compose("caddy")["networks"]["proxy"])
        for mount in service["volumes"]:
            self.assertTrue(Path(mount["source"]).is_relative_to(self.root))
            self.assertTrue((Path(mount["source"])).is_dir())

    def test_compose_output_does_not_contain_secret_values(self):
        self.provide_fixtures()
        for project in ["caddy", "odoo", "mariadb"]:
            model = self.compose(project)
            self.assertNotIn("fixture-only", json.dumps(model))
        odoo = self.compose("odoo")
        self.assertEqual(odoo["services"]["odoo"]["environment"]["PASSWORD_FILE"],
                         "/run/secrets/postgres_password")


class WordPressTest(PlatformCase):
    """Sites WordPress : modèle Compose, validation et préparation d'un site."""

    SITE = "my-blog"

    def add_site_fixture(self, site=SITE, extra=""):
        site_dir = self.root / "wordpress" / site
        (site_dir / "html").mkdir(parents=True)
        db = "wp_" + site.replace("-", "_")
        (site_dir / "site.env").write_text(
            f"WP_SITE={site}\nWP_DB_NAME={db}\nWP_DB_USER={db}\n"
            f"WP_TABLE_PREFIX=wp_\nWP_DOMAINS=exemple.be www.exemple.be\n{extra}")
        secret = self.root / "secrets/wordpress" / site / "db_password"
        secret.parent.mkdir(parents=True)
        secret.write_text("fixture-only-wordpress")

    def wordpress(self, site=SITE, *extra):
        result = subprocess.run(
            ["docker", "compose", "--env-file", str(self.root / ".env"),
             "--env-file", str(self.root / "wordpress" / site / "site.env"),
             "--project-name", f"odoo-vps-wp-{site}",
             "--file", str(REPO / "platform/wordpress/compose.yaml"),
             *extra, "config", "--format", "json"],
            env=self.env, text=True, capture_output=True, check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(result.stdout)

    def test_site_model_names_networks_and_secrets(self):
        self.provide_fixtures()
        self.add_site_fixture()
        model = self.wordpress()
        self.assertEqual(model["name"], "odoo-vps-wp-my-blog")
        self.assertEqual(set(model["services"]), {"wordpress"})
        service = model["services"]["wordpress"]
        self.assertEqual(service["image"], IMAGES["WORDPRESS_IMAGE"])
        self.assertEqual(service["pull_policy"], "never")
        self.assertNotIn("ports", service)
        self.assertEqual(service["networks"]["proxy"]["aliases"], ["wp-my-blog"])
        self.assertEqual(model["networks"]["proxy"]["name"], "odoo-vps-proxy")
        self.assertEqual(model["networks"]["database"]["name"], "odoo-vps-wordpress-db")
        self.assertTrue(all(network["external"] for network in model["networks"].values()))
        env = service["environment"]
        self.assertEqual(env["WORDPRESS_DB_HOST"], "wordpress-db")
        self.assertEqual(env["WORDPRESS_DB_NAME"], "wp_my_blog")
        self.assertEqual(env["WORDPRESS_DB_PASSWORD_FILE"], "/run/secrets/db_password")
        self.assertNotIn("fixture-only", json.dumps(model))
        html = next(m for m in service["volumes"] if m["target"] == "/var/www/html")
        self.assertEqual(Path(html["source"]), self.root / "wordpress/my-blog/html")
        self.assertFalse(html["bind"]["create_host_path"])

    def test_cli_runs_as_www_data_without_proxy_access(self):
        self.provide_fixtures()
        self.add_site_fixture()
        cli = self.wordpress(self.SITE, "--profile", "cli")["services"]["cli"]
        self.assertEqual(cli["user"], "33:33")
        self.assertEqual(set(cli["networks"]), {"database"})
        self.assertEqual(cli["image"], IMAGES["WORDPRESS_CLI_IMAGE"])

    def test_site_can_override_its_php_image(self):
        self.provide_fixtures()
        own = "wordpress@sha256:" + "7" * 64
        self.add_site_fixture(extra=f"WORDPRESS_IMAGE={own}\n")
        self.assertEqual(self.wordpress()["services"]["wordpress"]["image"], own)

    def test_check_platform_validates_sites(self):
        self.provide_fixtures()
        self.add_site_fixture()
        result = self.run_script("check-platform.sh")
        self.assertIn("wp-my-blog : configuration valide", result.stdout)

    def test_check_platform_rejects_site_without_secret_or_with_mutable_image(self):
        self.provide_fixtures()
        self.add_site_fixture(extra="WORDPRESS_IMAGE=wordpress:6.8-php8.3-apache\n")
        result = self.run_script("check-platform.sh", success=False)
        self.assertIn("référence d'image immuable", result.stderr)
        (self.root / "secrets/wordpress/my-blog/db_password").write_text("")
        result = self.run_script("check-platform.sh", success=False)
        self.assertIn("secret absent ou vide", result.stderr)

    def test_script_rejects_invalid_site_names(self):
        for name in ["Majuscule", "souligne_bas", "-tiret", "tiret-", "a" * 41]:
            with self.subTest(name=name):
                result = self.run_script("wordpress.sh", "add", name, "exemple.be", success=False)
                self.assertIn("nom de site invalide", result.stderr)

    def test_script_rejects_root_not_matching_env(self):
        env_file = self.root / ".env"
        env_file.write_text(env_file.read_text().replace(str(self.root), "/srv/docker"))
        result = self.run_script("wordpress.sh", "list", success=False)
        self.assertIn("ne correspond pas", result.stderr)

    def test_import_validates_formats_before_touching_the_site(self):
        import bz2, gzip, io, lzma, tarfile, zipfile
        self.add_site_fixture()
        files = Path(self.temp.name)
        sql = b"-- MySQL dump\nCREATE TABLE `abc_options` (x int);\n"
        tar_buffer = io.BytesIO()
        with tarfile.open(fileobj=tar_buffer, mode="w") as archive:
            info = tarfile.TarInfo("public_html/wp-content/index.php")
            info.size = 5
            archive.addfile(info, io.BytesIO(b"<?php"))
        raw_tar = tar_buffer.getvalue()
        (files / "dump.sql.bz2").write_bytes(bz2.compress(sql))
        (files / "dump.sql.xz").write_bytes(lzma.compress(sql))
        (files / "site.tar.bz2").write_bytes(bz2.compress(raw_tar))
        (files / "site.tar.gz").write_bytes(gzip.compress(raw_tar))
        (files / "binaire.sql").write_bytes(b"\x00\x01\x02" * 100)
        (files / "pas-un-tar.gz").write_bytes(gzip.compress(b"texte"))
        with zipfile.ZipFile(files / "site.zip", "w") as archive:
            archive.writestr("index.php", "<?php")

        def run(dump, archive):
            return self.run_script("wordpress.sh", "import", self.SITE,
                                   str(files / dump), str(files / archive), success=False)

        self.assertIn("zip non pris en charge", run("dump.sql.bz2", "site.zip").stderr)
        self.assertIn("ne ressemble pas à un dump SQL", run("binaire.sql", "site.tar.gz").stderr)
        self.assertIn("pas une archive tar", run("dump.sql.bz2", "pas-un-tar.gz").stderr)
        # Formats valides (bzip2, xz, gzip) : la validation passe, puis MariaDB
        # est demandée ; rien n'a été touché avant.
        for dump, archive in [("dump.sql.bz2", "site.tar.bz2"), ("dump.sql.xz", "site.tar.gz")]:
            with self.subTest(dump=dump):
                result = run(dump, archive)
                self.assertIn("formats reconnus", result.stderr)
                self.assertIn("MariaDB n'est pas démarrée", result.stderr)
        self.assertIn("WP_TABLE_PREFIX=wp_", (self.root / "wordpress/my-blog/site.env").read_text())

    def test_remove_requires_exact_confirmation(self):
        self.add_site_fixture()
        cases = [
            ((), "confirmation requise"),                      # pas de terminal
            (("--confirm=autre-site",), "confirmation incorrecte"),
            (("--oui",), "Usage"),
        ]
        for extra, message in cases:
            with self.subTest(extra=extra):
                result = self.run_script("wordpress.sh", "remove", self.SITE, *extra, success=False)
                self.assertIn(message, result.stderr)
        self.assertIn("site inconnu", self.run_script("wordpress.sh", "remove", "absent",
                                                      "--confirm=absent", success=False).stderr)
        # Bonne confirmation : MariaDB est ensuite exigée ; rien n'a été touché.
        result = self.run_script("wordpress.sh", "remove", self.SITE,
                                 f"--confirm={self.SITE}", success=False)
        self.assertIn("MariaDB n'est pas démarrée", result.stderr)
        self.assertTrue((self.root / "wordpress/my-blog/site.env").exists())
        self.assertFalse(any((self.root / "backups").glob("removed-*")))

    def test_add_normalizes_domains_and_refuses_paths(self):
        # Barre oblique finale retirée (cas du staging : « http://blog.staging/ »).
        self.run_script("wordpress.sh", "add", self.SITE, "http://my-blog.staging/",
                        "www.my-blog.exemple.be", success=False)
        self.assertIn("WP_DOMAINS=http://my-blog.staging www.my-blog.exemple.be\n",
                      (self.root / "wordpress/my-blog/site.env").read_text())
        for bad in ["http://site.be/blog", "site.be/", "https://", "site be", "ftp://site.be"]:
            with self.subTest(domain=bad):
                if bad == "site.be/":
                    continue  # barre finale seule : acceptée et retirée
                result = self.run_script("wordpress.sh", "add", "autre", bad, success=False)
                self.assertIn("domaine invalide", result.stderr)
                self.assertFalse((self.root / "wordpress/autre").exists())

    def test_add_prepares_site_and_keeps_its_secret(self):
        # Sans moteur Docker, add s'arrête après avoir préparé les fichiers.
        result = self.run_script("wordpress.sh", "add", self.SITE, "exemple.be", success=False)
        self.assertIn("MariaDB n'est pas démarrée", result.stderr)
        site_env = (self.root / "wordpress/my-blog/site.env").read_text()
        self.assertIn("WP_DB_NAME=wp_my_blog\n", site_env)
        self.assertIn("WP_DB_USER=wp_my_blog\n", site_env)
        secret = self.root / "secrets/wordpress/my-blog/db_password"
        value = secret.read_text().strip()
        self.assertRegex(value, r"^[a-f0-9]{64}$")
        self.assertEqual(stat.S_IMODE(secret.stat().st_mode), 0o444)
        self.assertEqual(stat.S_IMODE(secret.parent.stat().st_mode), 0o700)
        self.assertNotIn(value, site_env)
        self.run_script("wordpress.sh", "add", self.SITE, "exemple.be", "www.exemple.be", success=False)
        self.assertEqual(secret.read_text().strip(), value)
        self.assertIn("WP_DOMAINS=exemple.be www.exemple.be\n",
                      (self.root / "wordpress/my-blog/site.env").read_text())


class BackupTest(PlatformCase):
    """Sauvegarde : modèle restic, validation, arguments des scripts."""

    BACKUP_SECRETS = {
        "restic_repository": "s3:https://s3.gra.io.cloud.ovh.net/fixture-only-bucket/odoo-vps",
        "restic_password": "fixture-only-restic",
        "aws_credentials": "[default]\naws_access_key_id = fixture-only-id\n"
                           "aws_secret_access_key = fixture-only-key\n",
    }

    def provide_backup_secrets(self, skip=()):
        for name, value in self.BACKUP_SECRETS.items():
            if name not in skip:
                (self.root / "secrets/backup" / name).write_text(value)
        with (self.root / ".env").open("a") as stream:
            stream.write("RESTIC_IMAGE=restic/restic@sha256:" + "8" * 64 + "\nBACKUP_S3_REGION=gra\n")

    def test_restic_model_reads_secrets_from_files_only(self):
        self.provide_fixtures()
        self.provide_backup_secrets()
        model = self.compose("backup")
        self.assertEqual(model["name"], "odoo-vps-backup")
        service = model["services"]["restic"]
        self.assertEqual(service["pull_policy"], "never")
        self.assertEqual(service["environment"]["RESTIC_PASSWORD_FILE"], "/run/secrets/restic_password")
        self.assertEqual(service["environment"]["AWS_DEFAULT_REGION"], "gra")
        self.assertNotIn("fixture-only", json.dumps(model))
        # Aucun montage : l'ensemble passe par l'entrée standard.
        self.assertNotIn("volumes", service)
        for secret in model["secrets"].values():
            self.assertTrue(Path(secret["file"]).is_relative_to(self.root / "secrets/backup"))

    def test_check_platform_validates_backup_only_when_configured(self):
        self.provide_fixtures()
        self.assertNotIn("backup", self.run_script("check-platform.sh").stdout)
        self.provide_backup_secrets(skip=("restic_password",))
        result = self.run_script("check-platform.sh", success=False)
        self.assertIn("restic_password", result.stderr)
        (self.root / "secrets/backup/restic_password").write_text("fixture-only-restic")
        self.assertIn("backup : configuration valide", self.run_script("check-platform.sh").stdout)

    def test_backup_script_validates_arguments(self):
        self.provide_fixtures()
        result = self.run_script("platform-backup.sh", "--everything", success=False)
        self.assertIn("option inconnue", result.stderr)

    def test_backup_failure_before_any_work_is_logged(self):
        # Moteur Docker injoignable : arrêt immédiat, consigné pour le monitoring.
        self.provide_fixtures()
        result = self.run_script("platform-backup.sh", success=False)
        self.assertIn("moteur Docker injoignable", result.stderr)
        status = (self.root / "backups/backup-status.log").read_text()
        self.assertIn("result=failed\tstep=preflight", status)
        self.assertFalse(list((self.root / "backups").glob("*.partial")))
        self.assertFalse((self.root / "backups/.backup.lock").exists())

    def test_fetch_requires_configuration_and_a_set_identifier(self):
        self.provide_fixtures()
        result = self.run_script("platform-fetch.sh", "20261113T020000Z", success=False)
        self.assertIn("S3 non configuré", result.stderr)
        self.provide_backup_secrets()
        result = self.run_script("platform-fetch.sh", "latest", success=False)
        self.assertIn("identifiant invalide", result.stderr)
        existing = self.root / "backups/existing"
        existing.mkdir()
        result = self.run_script("platform-fetch.sh", "20261113T020000Z", str(existing), success=False)
        self.assertIn("existe déjà", result.stderr)

    def test_restore_test_latest_picks_newest_complete_set(self):
        self.provide_fixtures()
        result = self.run_script("platform-restore-test.sh", "latest", success=False)
        self.assertIn("aucun ensemble complet", result.stderr)
        for name in ["20261101T020000Z", "20261112T020000Z", "20261113T020000Z.partial", "s3-20261114T020000Z"]:
            (self.root / "backups" / name).mkdir()
        result = self.run_script("platform-restore-test.sh", "latest", success=False)
        # Le plus récent complet est choisi (vide ici : refusé comme incomplet).
        self.assertIn("20261112T020000Z", result.stderr)
        self.assertIn("ensemble invalide ou incomplet", result.stderr)

    def test_restore_test_rejects_incomplete_set(self):
        self.provide_fixtures()
        (self.root / "backups/20261113T020000Z.partial").mkdir()
        result = self.run_script("platform-restore-test.sh", "20261113T020000Z.partial", success=False)
        self.assertIn("ensemble invalide ou incomplet", result.stderr)
        self.assertFalse((self.root / "backups/restore-tests.log").exists())


class MonitorTest(PlatformCase):
    """Monitoring : alertes au changement d'état, sans moteur Docker."""

    CHECK_LOGS = False  # écrit à la main des journaux volontairement invalides

    def setUp(self):
        super().setUp()
        self.provide_fixtures()
        self.state = Path(self.temp.name) / "monitor.state"
        with (self.root / ".env").open("a") as stream:
            # Port fermé et délai court : contrôles HTTP rapides et en échec.
            stream.write(f"MONITOR_STATE_FILE={self.state}\nMONITOR_ODOO_URL=http://127.0.0.1:9\n"
                         "MONITOR_HTTP_TIMEOUT=1\nMONITOR_DISK_THRESHOLD=101\n")
            # Compte rendu quotidien testé à part (sinon il dépend de l'heure).
            stream.write("MONITOR_DAILY_REPORT=off\n")

    def test_reports_new_problems_once_then_as_ongoing(self):
        first = self.run_script("platform-monitor.sh", success=False)
        # Sans moteur Docker : un seul problème, pas une alerte par conteneur.
        self.assertIn("🔴 odoo-vps : moteur Docker injoignable", first.stdout)
        self.assertNotIn("conteneur caddy", first.stdout)
        self.assertIn("🔴 odoo-vps : aucune sauvegarde complète", first.stdout)
        self.assertIn("🔴 odoo-vps : Odoo (direct) injoignable : nom inconnu", first.stdout)
        self.assertIn("backup:none", self.state.read_text())
        second = self.run_script("platform-monitor.sh", success=False)
        self.assertNotIn("🔴", second.stdout)
        self.assertIn("en cours : aucune sauvegarde complète", second.stdout)

    def test_backup_and_restore_checks(self):
        (self.root / "backups/20200101T000000Z").mkdir()
        log = self.root / "backups/restore-tests.log"
        log.write_text("2026-11-13T07:52:17Z\tset=20261113T020000Z\tsource=y\tresult=failed\tduree=1s\t\n")
        out = self.run_script("platform-monitor.sh", success=False).stdout
        self.assertIn("dernière sauvegarde complète il y a", out)
        self.assertIn("dernier test de restauration en échec", out)
        self.assertNotIn("aucune sauvegarde complète", out)

    def set_report(self, value):
        env = self.root / ".env"
        env.write_text(env.read_text().replace("MONITOR_DAILY_REPORT=off", f"MONITOR_DAILY_REPORT={value}"))

    def test_details_lists_every_check_without_changing_state(self):
        out = self.run_script("platform-monitor.sh", "--details", success=False).stdout
        self.assertIn("✓ disque", out)
        self.assertIn("✗ moteur Docker injoignable", out)
        self.assertIn("· copie S3 : non configurée", out)
        self.assertIn("· Odoo (public) : non contrôlé", out)
        self.assertIn("· Telegram : non configuré", out)
        self.assertRegex(out, r"\d+ contrôles, \d+ problème\(s\)")
        self.assertNotIn("🔴", out)
        self.assertEqual(self.state.read_text() if self.state.exists() else "", "")

    def test_daily_report_once_per_day(self):
        self.set_report("00:00")
        first = self.run_script("platform-monitor.sh", success=False).stdout
        self.assertIn("⚠️ odoo-vps : ", first)
        self.assertIn("problème(s) en cours", first)
        second = self.run_script("platform-monitor.sh", success=False).stdout
        self.assertNotIn("⚠️", second)

    def test_daily_report_off_or_invalid(self):
        self.assertNotIn("⚠️", self.run_script("platform-monitor.sh", success=False).stdout)
        self.set_report("7h30")
        result = self.run_script("platform-monitor.sh", success=False)
        self.assertIn("MONITOR_DAILY_REPORT invalide", result.stderr)

    def write_status(self, *lines):
        (self.root / "backups/backup-status.log").write_text("".join(line + "\n" for line in lines))

    def status_line(self, set_id, result, step, s3):
        return f"2026-11-16T15:00:00Z\tset={set_id}\tresult={result}\tstep={step}\ts3={s3}"

    def recent_id(self, hours_ago=1):
        import datetime
        moment = datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(hours=hours_ago)
        return moment.strftime("%Y%m%dT%H%M%SZ")

    def test_last_backup_failure_is_reported(self):
        self.write_status(self.status_line(self.recent_id(), "failed", "s3_copy", "failed"))
        out = self.run_script("platform-monitor.sh", success=False).stdout
        self.assertIn("dernière sauvegarde en échec (étape : copie S3)", out)

    def test_s3_copy_age_is_checked_when_configured(self):
        (self.root / "secrets/backup/restic_repository").write_text("s3:https://exemple/b/p")
        # Sauvegardes locales réussies, mais aucune copie S3 : signalé.
        self.write_status(self.status_line(self.recent_id(), "ok", "local_purge", "not_configured"))
        out = self.run_script("platform-monitor.sh", success=False).stdout
        self.assertIn("copie S3 : aucune réussite enregistrée", out)
        # Dernière copie S3 trop ancienne, même si la dernière exécution est réussie.
        self.write_status(self.status_line(self.recent_id(50), "ok", "local_purge", "sent"),
                          self.status_line(self.recent_id(1), "failed", "s3_copy", "failed"))
        out = self.run_script("platform-monitor.sh", success=False).stdout
        self.assertIn("copie S3 : dernière réussie il y a 50 h", out)
        self.assertIn("dernière sauvegarde en échec (étape : copie S3)", out)
        # Copie récente : plus de problème S3.
        self.write_status(self.status_line(self.recent_id(2), "ok", "local_purge", "sent"))
        out = self.run_script("platform-monitor.sh", "--details", success=False).stdout
        self.assertIn("✓ copie S3 : dernière réussie il y a 2 h", out)
        self.assertIn("✓ dernière exécution de la sauvegarde : SUCCÈS", out)

    def write_raw(self, name, text):
        (self.root / "backups" / name).write_text(text)

    def monitor(self, *args):
        return self.run_script("platform-monitor.sh", *args, success=False).stdout

    def configure_s3(self):
        (self.root / "secrets/backup/restic_repository").write_text("s3:https://exemple/b/p")

    def test_status_line_must_have_exactly_the_five_fields(self):
        sid = self.recent_id()
        ok = self.status_line(sid, "ok", "local_purge", "sent")
        for line in (ok + "\ts3=sent", ok.rsplit("\t", 1)[0], ok.replace("result=ok", "result=okay"),
                     ok.replace("local_purge", "purge locale"), ok.replace("s3=sent", "s3=envoyé"),
                     ok.replace("set=", "ensemble=")):
            with self.subTest(line=line):
                self.write_status(line)
                out = self.monitor("--details")
                self.assertIn("dernière sauvegarde en échec", out)
                self.assertNotIn("✓ dernière exécution de la sauvegarde", out)
        self.write_status(ok)
        self.assertIn("✓ dernière exécution de la sauvegarde : SUCCÈS", self.monitor("--details"))

    def test_s3_marker_in_wrong_position_does_not_count(self):
        self.configure_s3()
        sid = self.recent_id()
        extra = self.status_line(sid, "ok", "local_purge", "not_attempted") + "\ts3=sent"
        four = f"2026-11-16T15:00:00Z\tset={sid}\tresult=ok\ts3=sent"
        for line in (extra, four, self.status_line(sid, "ok", "local_purge", "sent").replace("s3=", "x=")):
            with self.subTest(line=line):
                self.write_status(line)
                self.assertIn("copie S3 : aucune réussite enregistrée", self.monitor())

    def test_old_vocabulary_is_never_understood(self):
        self.configure_s3()
        sid = self.recent_id()
        self.write_status(f"2026-11-16T15:00:00Z\tensemble={sid}\tresultat=SUCCÈS\tetape=purge locale\ts3=envoyé")
        out = self.monitor()
        self.assertIn("dernière sauvegarde en échec", out)
        self.assertIn("copie S3 : aucune réussite enregistrée", out)
        self.write_raw("restore-tests.log",
                       f"{self.recent_id()}\tensemble=x\tsource=y\tresultat=SUCCÈS\tduree=1s\t\n")
        self.assertIn("dernier test de restauration en échec", self.monitor())

    def test_failed_last_run_with_recent_s3_copy_alerts_only_the_run(self):
        self.configure_s3()
        self.write_status(self.status_line(self.recent_id(3), "ok", "local_purge", "sent"),
                          self.status_line(self.recent_id(1), "failed", "odoo", "not_attempted"))
        out = self.monitor("--details")
        self.assertIn("dernière sauvegarde en échec (étape : Odoo)", out)
        self.assertIn("✓ copie S3 : dernière réussie il y a 3 h", out)
        self.assertNotIn("backup:s3", self.state.read_text())

    def test_failure_after_a_successful_s3_upload_counts_as_a_s3_copy(self):
        self.configure_s3()
        self.write_status(self.status_line(self.recent_id(2), "failed", "local_purge", "sent"))
        out = self.monitor("--details")
        self.assertIn("dernière sauvegarde en échec (étape : purge locale)", out)
        self.assertIn("✓ copie S3 : dernière réussie il y a 2 h", out)

    def test_s3_copy_uses_last_valid_sent_line_and_its_set(self):
        self.configure_s3()
        old, new = self.recent_id(60), self.recent_id(2)
        self.write_status(self.status_line(old, "ok", "local_purge", "sent"),
                          self.status_line(new, "ok", "local_purge", "sent") + "\textra",
                          self.status_line(self.recent_id(1), "ok", "local_purge", "not_configured"))
        self.assertIn("copie S3 : dernière réussie il y a 60 h", self.monitor())

    def test_missing_or_empty_logs_keep_their_alerts(self):
        self.configure_s3()
        out = self.monitor()
        self.assertIn("backup:s3", self.state.read_text())
        self.assertIn("copie S3 : aucune réussite enregistrée", out)
        self.assertIn("restore:none", self.state.read_text())
        self.write_raw("backup-status.log", "")
        self.write_raw("restore-tests.log", "")
        self.assertIn("copie S3 : aucune réussite enregistrée", self.monitor())
        self.assertIn("aucun test de restauration enregistré", self.monitor())

    def restore_line(self, detail="", result="ok", duree="duree=3s", set_field="set=20261113T020000Z", hours=1):
        return f"{self.recent_id(hours)}\t{set_field}\tsource=y\tresult={result}\t{duree}\t{detail}\n"

    def test_restore_test_verdict_ignores_free_detail(self):
        self.write_raw("backup-status.log", "")
        misleading = ["bidon\tresult=ok\tduree=1s\tx", "result=ok", "\tresult=ok\t", "set=z\tsource=q\tresult=ok\tduree=1s\t"]
        for detail in misleading:
            with self.subTest(detail=detail):
                self.write_raw("restore-tests.log", self.restore_line(detail, result="failed"))
                self.assertIn("dernier test de restauration en échec", self.monitor())
        self.write_raw("restore-tests.log", self.restore_line("détail libre result=failed"))
        self.assertIn("✓ test de restauration : SUCCÈS", self.monitor("--details"))
        self.write_raw("restore-tests.log", self.restore_line())
        self.assertIn("✓ test de restauration : SUCCÈS", self.monitor("--details"))
        # Détail avec retour à la ligne : la dernière ligne n'est plus une ligne de journal.
        self.write_raw("restore-tests.log", self.restore_line("ligne1\nresult=ok\tduree=1s\t"))
        self.assertIn("dernier test de restauration en échec", self.monitor())

    def test_restore_test_line_with_missing_or_altered_field_is_a_failure(self):
        ok = self.restore_line("d").rstrip("\n").split("\t")
        variants = [ok[:1] + ok[2:], ok[:2] + ok[3:], ok[:3] + ok[4:], ok[:4], ok[:5],
                    ok[:4] + ["duree=3"] + ok[5:], ok[:4] + ["duree=xs"] + ok[5:],
                    ok[:1] + ["ensemble=x"] + ok[2:], ok[:3] + ["result=okay"] + ok[4:],
                    ok[:3] + ["resultat=SUCCÈS"] + ok[4:]]
        for fields in variants:
            with self.subTest(fields=fields):
                self.write_raw("restore-tests.log", "\t".join(fields) + "\n")
                self.assertIn("dernier test de restauration en échec", self.monitor())

    def test_restore_test_age_comes_from_the_first_field(self):
        self.write_raw("restore-tests.log", self.restore_line(hours=24 * 40))
        self.assertIn("dernier test de restauration il y a", self.monitor())

    CORPUS = REPO / "tests/fixtures/journal-corpus.tsv"

    def corpus(self, journal):
        import datetime
        now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        for line in self.CORPUS.read_text(encoding="utf-8").splitlines():
            if line and not line.startswith("#"):
                kind, content, verdict = line.split("\t")
                if kind == journal:
                    text = content.replace("@TS@", now).replace("\\x1b", "\x1b").replace("\\t", "\t").replace("\\r", "\r").replace("\\n", "\n")
                    yield content, text, verdict

    def test_shared_corpus_backup_status(self):
        for content, text, verdict in self.corpus("status"):
            with self.subTest(line=content):
                (self.root / "backups/backup-status.log").write_bytes(text.encode())
                out = self.monitor("--details")
                self.assertEqual("✓ dernière exécution de la sauvegarde : SUCCÈS" in out, verdict == "ok", out)

    def test_shared_corpus_restore_tests(self):
        for content, text, verdict in self.corpus("tests"):
            with self.subTest(line=content):
                (self.root / "backups/restore-tests.log").write_bytes(text.encode())
                out = self.monitor("--details")
                self.assertEqual("✓ test de restauration : SUCCÈS" in out, verdict == "ok", out)

    def test_alert_names_the_step_with_its_french_label(self):
        labels = {"preflight": "vérifications de départ", "lock": "verrou", "odoo": "Odoo", "wordpress": "WordPress",
                  "couchdb": "CouchDB", "base_files": "Caddy, secrets, empreintes", "s3_copy": "copie S3",
                  "local_purge": "purge locale"}
        for code, label in labels.items():
            with self.subTest(code=code):
                self.write_status(self.status_line(self.recent_id(), "failed", code, "failed"))
                self.assertIn(f"dernière sauvegarde en échec (étape : {label}) :", self.monitor())
        self.write_status(self.status_line(self.recent_id(), "failed", "inconnue", "failed"))
        self.assertIn("(étape : inconnue)", self.monitor())

    def test_s3_copy_ignores_blank_lines_and_cr(self):
        self.configure_s3()
        line = self.status_line(self.recent_id(2), "failed", "local_purge", "sent")
        (self.root / "backups/backup-status.log").write_bytes((line + "\r\n\n\n").encode())
        self.assertIn("✓ copie S3 : dernière réussie il y a 2 h", self.monitor("--details"))

    def test_restore_tests_identifier_must_look_like_a_set_id(self):
        for bad in ("set=", "set=?", "set=a b"):
            with self.subTest(bad=bad):
                self.write_raw("restore-tests.log", self.restore_line(set_field=bad))
                self.assertIn("dernier test de restauration en échec", self.monitor())

    def test_lone_cr_line_and_internal_cr(self):
        # Un CR final est ignoré, une ligne réduite à CR est vide ; un CR interne invalide la ligne.
        ok = self.status_line(self.recent_id(), "ok", "local_purge", "sent")
        (self.root / "backups/backup-status.log").write_bytes((ok + "\n\r").encode())
        self.assertIn("✓ dernière exécution de la sauvegarde : SUCCÈS", self.monitor("--details"))
        (self.root / "backups/backup-status.log").write_bytes((ok.replace("result=ok", "result=ok\r") + "\n").encode())
        self.assertIn("✗ dernière sauvegarde en échec", self.monitor("--details"))

    def test_resolution_is_announced(self):
        self.state.write_text("disk\n")
        out = self.run_script("platform-monitor.sh", success=False).stdout
        self.assertIn("✅ odoo-vps : problème résolu (disk)", out)


class ImageTest(PlatformCase):
    """Mise à jour d'image : refus vérifiés avant tout appel à Docker."""

    def test_refuses_data_bearing_images_and_mutable_references(self):
        cases = [
            (("ODOO_IMAGE", "odoo:19.0"), "changement refusé"),
            (("POSTGRES_IMAGE", "postgres:16"), "changement refusé"),
            (("AUTRE_IMAGE", "x:1"), "variable inconnue"),
            (("CADDY_IMAGE", "caddy"), "tag explicite attendu"),
            (("CADDY_IMAGE", "caddy@sha256:" + "3" * 64), "tag explicite attendu"),
            (("CADDY_IMAGE", "caddy:2", "--site", "blog"), "ne s'applique qu'à WORDPRESS_IMAGE"),
            (("WORDPRESS_IMAGE", "wordpress:6.8", "--site", "absent"), "site inconnu"),
        ]
        for args, message in cases:
            with self.subTest(args=args):
                result = self.run_script("platform-image.sh", *args, success=False)
                self.assertIn(message, result.stderr)
        self.assertFalse((self.root / "backups/image-changes.log").exists())


class MigrateOdooTest(PlatformCase):
    """Déplacement d'Odoo : arguments et préconditions, sans moteur Docker."""

    def setUp(self):
        super().setUp()
        self.old = Path(self.temp.name) / "ancien" / "odoo-vps"
        self.old.mkdir(parents=True)
        (self.old / "compose.yaml").write_text("services:\n  postgres:\n    image: postgres:16\n")
        (self.old / ".env").write_text("POSTGRES_USER=odoo\nPOSTGRES_PASSWORD=fixture-only\n")

    def migrate(self, phase, old=None, success=False):
        result = subprocess.run(
            ["bash", str(REPO / "scripts/platform-migrate-odoo.sh"), phase,
             str(old or self.old), str(self.root)],
            env=self.env, text=True, capture_output=True, check=False,
        )
        if success:
            self.assertEqual(result.returncode, 0, result.stderr)
        else:
            self.assertNotEqual(result.returncode, 0, result.stderr)
        return result

    def test_rejects_unknown_phase_and_invalid_source(self):
        self.assertIn("phase inconnue", self.migrate("tout").stderr)
        self.assertIn("ancien dossier invalide", self.migrate("inventory", old=self.root / "absent").stderr)

    def test_parked_legacy_install_is_explained(self):
        sleeping = self.root / "sleeping"
        sleeping.mkdir()
        (sleeping / ".env").write_text("POSTGRES_USER=odoo\n")
        (sleeping / "compose.yaml.legacy").write_text("services: {}\n")
        self.assertIn("compose.yaml.legacy", self.migrate("rollback", old=sleeping).stderr)

    def test_phases_require_their_predecessors(self):
        self.assertIn("lancer d'abord la phase inventory", self.migrate("freeze-copy").stderr)
        self.assertIn("lancer d'abord inventory et freeze-copy", self.migrate("start").stderr)
        # Inventaire présent mais copie non terminée : start toujours refusé.
        migration = self.root / "backups/migration"
        migration.mkdir(parents=True, exist_ok=True)
        (migration / "inventory.txt").write_text("odoo_version=Odoo Server 19.0\n")
        self.assertIn("copie complète", self.migrate("start").stderr)
        # Témoin de copie : la phase passe ses préconditions (puis demande Docker).
        (migration / "copy-done").write_text("2026-11-13T10:00:00Z\n")
        self.assertIn("moteur Docker injoignable", self.migrate("start").stderr)

    def test_reset_copy_requires_docker(self):
        self.assertIn("moteur Docker injoignable", self.migrate("reset-copy").stderr)

    def test_inventory_requires_docker_and_writes_nothing_without_it(self):
        self.assertIn("moteur Docker injoignable", self.migrate("inventory").stderr)
        self.assertNotIn("ODOO_IMAGE=sha256", (self.root / ".env").read_text())


class PlatformOdooTest(PlatformCase):
    """Opérations Odoo : refus vérifiés sans moteur Docker."""

    def test_rejects_unknown_command_and_needs_postgres(self):
        result = subprocess.run(["bash", str(REPO / "scripts/platform-odoo.sh"), "tout", str(self.root)],
                                env=self.env, text=True, capture_output=True, check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("commande inconnue", result.stderr)
        for command in ["init", "update"]:
            with self.subTest(command=command):
                result = subprocess.run(["bash", str(REPO / "scripts/platform-odoo.sh"), command, str(self.root)],
                                        env=self.env, text=True, capture_output=True, check=False)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("PostgreSQL d'Odoo n'est pas démarré", result.stderr)


class RestoreCompletenessTest(PlatformCase):
    """Test de restauration : un ensemble incomplet doit échouer, sans Docker."""

    def setUp(self):
        super().setUp()
        self.provide_fixtures()

    def make_set(self, set_id, files, expected=(), root=None):
        import hashlib
        directory = self.root / "backups" / set_id
        directory.mkdir(parents=True, exist_ok=True)
        for relative, content in files.items():
            path = directory / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(content)
        manifest = [f"id={set_id}", f"platform_root={root or self.root}"]
        manifest += [f"attendu={item}" for item in expected]
        (directory / "manifest.txt").write_text("\n".join(manifest) + "\n")
        sums = []
        for path in sorted(directory.rglob("*")):
            if path.is_file() and path.name != "SHA256SUMS":
                digest = hashlib.sha256(path.read_bytes()).hexdigest()
                sums.append(f"{digest}  ./{path.relative_to(directory)}")
        (directory / "SHA256SUMS").write_text("\n".join(sums) + "\n")
        return set_id

    ODOO = {"odoo/globals.sql": "roles", "odoo/db-odoo.sql": "dump", "odoo/filestore.tar": "tar"}
    SITE = {"wordpress/blog/db.sql": "dump", "wordpress/blog/html.tar": "tar",
            "wordpress/blog/site.env": "WP_SITE=blog\n"}

    def restore(self, set_id):
        return self.run_script("platform-restore-test.sh", set_id, success=False)

    def now_id(self, hours=1):
        import datetime
        moment = datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(hours=hours)
        return moment.strftime("%Y%m%dT%H%M%SZ")

    def test_odoo_missing_while_platform_has_odoo_data(self):
        (self.root / "odoo/postgres/PG_VERSION").write_text("16\n")
        result = self.restore(self.make_set(self.now_id(), self.SITE))
        self.assertIn("ensemble incomplet", result.stderr)
        self.assertIn("odoo(données présentes sur la plateforme)", result.stderr)
        self.assertIn("\tresult=failed\t", (self.root / "backups/restore-tests.log").read_text())

    FORGED = "2026-12-01T00:00:00Z\tset=20261113T020000Z\tsource=a\tresult=ok\tduree=1s\td"

    def one_line(self, text, fields=6):
        lines = text.split("\n")
        self.assertEqual(lines[-1], "")
        self.assertEqual(len(lines), 2, text)
        self.assertEqual(len(lines[0].split("\t")), fields, text)
        return lines[0]

    def test_forged_set_directory_name_cannot_inject_a_line(self):
        # Le chemin de l'ensemble est écrit dans source= : un nom contenant LF + une fausse ligne ne crée ni ligne ni champ.
        set_id = self.now_id()
        self.make_set(set_id, self.SITE)
        forged = self.root / "backups" / f"{set_id}\n{self.FORGED}"
        (self.root / "backups" / set_id).rename(forged)
        self.run_script("platform-restore-test.sh", str(forged), success=False)
        line = self.one_line((self.root / "backups/restore-tests.log").read_text())
        self.assertIn("result=failed", line.split("\t")[3])
        self.assertNotIn("\r", line)
        # le monitor réel ne voit aucun succès (ni forgé, ni autre)
        out = self.run_script("platform-monitor.sh", "--details", success=False).stdout
        self.assertIn("dernier test de restauration en échec", out)
        self.assertNotIn("✓ test de restauration", out)

    def test_forged_manifest_values_cannot_add_fields(self):
        # Détail (composant annoncé) et identifiant : tabulations et CR neutralisés dans le journal seulement.
        set_id = self.now_id()
        self.make_set(set_id, self.SITE, expected=["odoo\tresult=ok\tduree=1s\tz\rw"])
        result = self.restore(set_id)
        self.assertIn("absent : odoo\tresult=ok\tduree=1s\tz", result.stderr)  # message humain inchangé (tabulation conservée)
        line = self.one_line((self.root / "backups/restore-tests.log").read_text())
        fields = line.split("\t")
        self.assertEqual(fields[3], "result=failed")
        self.assertIn("odoo result=ok duree=1s z w(annoncé)", fields[5])
        # id d'ensemble avec tabulation : champ unique, donc illisible pour les lecteurs (jamais un succès)
        (self.root / "backups/restore-tests.log").unlink()
        odd = f"{self.now_id()}\tx"
        self.make_set(odd, self.SITE)
        self.restore(odd)
        line = self.one_line((self.root / "backups/restore-tests.log").read_text())
        self.assertRegex(line.split("\t")[1], r"^set=\d+T\d+Z x$")

    def test_journal_field_function(self):
        out = subprocess.run(
            ["bash", "-c", 'source "$1"; printf "[%s]" "$(journal_field $\'a\\tb\\rc\\nd\')"', "x",
             str(REPO / "scripts/lib/platform.sh")], text=True, capture_output=True, check=True).stdout
        self.assertEqual(out, "[a b c d]")

    def test_every_free_journal_value_goes_through_journal_field(self):
        for name in ("platform-restore-test.sh", "platform-restore.sh"):
            text = (REPO / "scripts" / name).read_text(encoding="utf-8")
            blocks = re.findall(r"printf '%s\\t[^;]*?>>\s*\"\$\{ROOT\}/backups/restore-(?:runs|tests)\.log\"", text, re.S)
            self.assertTrue(blocks, name)
            for block in blocks:
                block = re.sub(r'\$\(journal_field "[^"]*"\)', "", block)
                for bare in ('"${SET_ID}"', '"${SET_ID:-?}"', '"${SET}"', '"${DETAILS}"', '"${comp}"', '"$1"'):
                    self.assertNotIn(bare, block, f"{name} : {bare} écrit sans journal_field")

    def test_component_announced_but_missing(self):
        result = self.restore(self.make_set(self.now_id(), self.ODOO, expected=["odoo", "wordpress:blog"]))
        self.assertIn("wordpress:blog(annoncé)", result.stderr)

    def test_existing_site_missing_from_set(self):
        site = self.root / "wordpress/blog"
        site.mkdir(parents=True)
        (site / "site.env").write_text("WP_SITE=blog\nWP_DOMAINS=blog.be\n")
        result = self.restore(self.make_set(self.now_id(), self.ODOO))
        self.assertIn("wordpress:blog(présent sur la plateforme)", result.stderr)

    def test_empty_set(self):
        self.assertIn("ensemble vide", self.restore(self.make_set(self.now_id(), {})).stderr)

    def test_set_from_another_root_skips_live_comparison(self):
        (self.root / "odoo/postgres/PG_VERSION").write_text("16\n")
        result = self.restore(self.make_set(self.now_id(), self.SITE, root="/srv/ailleurs"))
        self.assertIn("contrôle par rapport à la plateforme ignoré", result.stderr)
        self.assertNotIn("ensemble incomplet", result.stderr)

    COUCHDB = {"couchdb/data.tar": "tar", "couchdb/local.tar": "tar"}

    def test_couchdb_announced_but_missing(self):
        result = self.restore(self.make_set(self.now_id(), self.ODOO, expected=["odoo", "couchdb"]))
        self.assertIn("couchdb(annoncé)", result.stderr)

    def test_couchdb_data_on_platform_but_missing_from_set(self):
        (self.root / "couchdb/data/_dbs.couch").write_text("x")
        result = self.restore(self.make_set(self.now_id(), self.SITE))
        self.assertIn("couchdb(données présentes sur la plateforme)", result.stderr)

    def test_set_with_only_couchdb_is_not_empty(self):
        result = self.restore(self.make_set(self.now_id(), self.COUCHDB, expected=["couchdb"]))
        self.assertIn("ensemble complet : couchdb", result.stderr)
        self.assertNotIn("ensemble vide", result.stderr)

    def test_complete_set_passes_completeness(self):
        (self.root / "odoo/postgres/PG_VERSION").write_text("16\n")
        site = self.root / "wordpress/blog"
        site.mkdir(parents=True)
        (site / "site.env").write_text("WP_SITE=blog\n")
        result = self.restore(self.make_set(self.now_id(), {**self.ODOO, **self.SITE},
                                            expected=["odoo", "wordpress:blog"]))
        self.assertIn("ensemble complet : odoo wordpress:blog", result.stderr)
        self.assertNotIn("ensemble incomplet", result.stderr)


class FakeEngine:
    """Faux docker et restic dans le PATH (aucun moteur) : état dans self.fake."""

    FAKE_DOCKER = r"""#!/bin/sh
echo "$*" >> "$FAKE_DIR/calls.log"
case "$1" in
	info) exit 0 ;;
	image)
		case "$2" in
			inspect)
				# Les images à ID local manquent tant qu'elles ne sont pas chargées.
				case "$3" in sha256:*) [ ! -f "$FAKE_DIR/absent" ] || [ -f "$FAKE_DIR/loaded" ] || exit 1 ;; esac
				exit 0 ;;
			load) cat > /dev/null; [ -n "$FAKE_LOAD_NOOP" ] || touch "$FAKE_DIR/loaded"; exit 0 ;;
			save) [ -z "$FAKE_SAVE_FAIL" ] || exit 1; echo IMAGEDATA; exit 0 ;;
		esac ;;
	compose)
		while [ "$1" != restic ] && [ $# -gt 0 ]; do shift; done
		shift
		tag=""; prev=""; compact=""
		for arg in "$@"; do [ "$prev" = --tag ] && tag="$arg"; [ "$arg" = --compact ] && compact=1; prev="$arg"; done
		case "$1" in
			cat) [ -z "$FAKE_CAT_FAIL" ] || exit 1; exit 0 ;;
			snapshots)
				if [ -n "$compact" ]; then
					echo "ID        Time   Host      Tags"; echo "-----"
					while read -r line; do echo "abcd1234  now    odoo-vps  $line"; done < "$FAKE_DIR/tags"
					echo "-----"
				elif grep -qxF "$tag" "$FAKE_DIR/tags" 2> /dev/null; then echo '[{"id":"a"}]'; else echo '[]'; fi ;;
			backup) cat > /dev/null; [ -z "$FAKE_BACKUP_FAIL" ] || exit 1; echo "$tag" >> "$FAKE_DIR/tags" ;;
			dump) echo IMAGEDATA ;;
			forget) echo "forget $tag" >> "$FAKE_DIR/forgotten"
				grep -vxF "$tag" "$FAKE_DIR/tags" > "$FAKE_DIR/tags.new"; mv "$FAKE_DIR/tags.new" "$FAKE_DIR/tags" ;;
			check) exit 0 ;;
		esac ;;
esac
exit 0
"""

    def setup_fake_engine(self):
        self.fake = Path(self.temp.name) / "fake"
        self.fake.mkdir()
        docker = self.fake / "docker"
        docker.write_text(self.FAKE_DOCKER)
        docker.chmod(0o755)
        self.env["PATH"] = f"{self.fake}:{self.env['PATH']}"
        self.env["FAKE_DIR"] = str(self.fake)
        (self.fake / "tags").write_text("")

    def calls(self):
        return (self.fake / "calls.log").read_text()


class ImagesOnlyBackupTest(FakeEngine, PlatformCase):
    """platform-backup.sh --images-only, avec de faux docker et restic (aucun moteur)."""

    BACKUP_SECRETS = BackupTest.BACKUP_SECRETS
    provide_backup_secrets = BackupTest.provide_backup_secrets

    def setUp(self):
        super().setUp()
        self.provide_fixtures()
        self.provide_backup_secrets()
        self.setup_fake_engine()

    def images(self, success=True):
        return self.run_script("platform-backup.sh", "--images-only", success=success)

    def test_only_non_pullable_images_are_sent_then_skipped(self):
        result = self.images()
        self.assertIn("terminé : 2 image(s) envoyée(s)", result.stderr)
        tags = (self.fake / "tags").read_text().split()
        self.assertEqual(sorted(tags), sorted(f"image:{IMAGES[k]}" for k in ("ODOO_IMAGE", "POSTGRES_IMAGE")))
        log = (self.root / "backups/images-status.log").read_text()
        self.assertEqual(log.count("resultat=SAUVÉ"), 2)
        saves = self.calls().count("image save")
        # Deuxième exécution : tout existe déjà, aucune image n'est relue.
        result = self.images()
        self.assertIn("terminé : 0 image(s) envoyée(s)", result.stderr)
        self.assertEqual(self.calls().count("image save"), saves)
        self.assertEqual((self.root / "backups/images-status.log").read_text().count("DÉJÀ PRÉSENT"), 2)

    def test_never_touches_the_regular_status_log_or_platform_tag(self):
        self.images()
        self.assertFalse((self.root / "backups/backup-status.log").exists())
        self.assertNotIn("platform", (self.fake / "tags").read_text().replace("image:", ""))

    def test_requires_s3(self):
        (self.root / "secrets/backup/restic_repository").unlink()
        result = self.images(success=False)
        self.assertIn("S3 non configuré", result.stderr)
        self.assertIn("resultat=ÉCHEC", (self.root / "backups/images-status.log").read_text())

    def test_failed_save_is_logged_and_partial_snapshot_removed(self):
        self.env["FAKE_SAVE_FAIL"] = "1"
        result = self.images(success=False)
        self.assertIn("n'a pas pu être copiée", result.stderr)
        self.assertEqual((self.root / "backups/images-status.log").read_text().count("resultat=ÉCHEC"), 2)
        self.assertEqual((self.fake / "forgotten").read_text().count("forget image:"), 2)
        # Le snapshot que restic crée sur une entrée vide est bien retiré.
        self.assertEqual((self.fake / "tags").read_text().strip(), "")
        self.assertFalse((self.root / "backups/.images.lock").exists())

    def test_running_copy_blocks_a_second_one(self):
        (self.root / "backups/.images.lock").mkdir()
        result = self.images(success=False)
        self.assertIn("déjà en cours", result.stderr)
        self.assertTrue((self.root / "backups/.images.lock").exists())


class BackupJournalTest(FakeEngine, PlatformCase):
    """backup-status.log écrit par une vraie exécution de platform-backup.sh (faux docker et restic)."""

    BACKUP_SECRETS = BackupTest.BACKUP_SECRETS
    provide_backup_secrets = BackupTest.provide_backup_secrets

    def setUp(self):
        super().setUp()
        self.provide_fixtures()
        self.setup_fake_engine()

    def backup(self, success=True):
        return self.run_script("platform-backup.sh", success=success)

    def status(self):
        lines = (self.root / "backups/backup-status.log").read_text().splitlines()
        self.assertEqual(len(lines), 1)
        fields = lines[0].split("\t")
        self.assertEqual(len(fields), 5)
        return [f.split("=", 1)[1] for f in fields[1:]]

    def test_success_with_s3(self):
        self.provide_backup_secrets()
        self.backup()
        sid, result, step, s3 = self.status()
        self.assertEqual((result, step, s3), ("ok", "local_purge", "sent"))
        self.assertTrue((self.root / "backups" / sid).is_dir())

    def test_success_without_s3(self):
        self.backup()
        self.assertEqual(self.status()[1:], ["ok", "local_purge", "not_configured"])

    def test_early_failure_with_s3_configured_is_not_attempted(self):
        self.provide_backup_secrets()
        self.env["DOCKER_HOST"] = "unix:///nonexistent-platform-test.sock"
        (self.fake / "docker").unlink()
        result = self.backup(success=False)
        self.assertIn("moteur Docker injoignable", result.stderr)
        self.assertEqual(self.status()[1:], ["failed", "preflight", "not_attempted"])

    def test_lock_failure(self):
        self.provide_backup_secrets()
        (self.root / "backups/.backup.lock").mkdir()
        result = self.backup(success=False)
        self.assertIn("une sauvegarde est déjà en cours", result.stderr)
        self.assertEqual(self.status()[1:], ["failed", "lock", "not_attempted"])

    def test_s3_failure(self):
        self.provide_backup_secrets()
        self.env["FAKE_BACKUP_FAIL"] = "1"
        result = self.backup(success=False)
        self.assertIn("S3 : envoi en échec", result.stderr)
        self.assertEqual(self.status()[1:], ["failed", "s3_copy", "failed"])

    def test_unreachable_s3_repository(self):
        self.provide_backup_secrets()
        self.env["FAKE_CAT_FAIL"] = "1"
        result = self.backup(success=False)
        self.assertIn("dépôt restic inaccessible", result.stderr)
        self.assertEqual(self.status()[1:], ["failed", "s3_copy", "failed"])

    def test_local_purge_failure_after_s3_upload(self):
        if os.geteuid() == 0:
            self.skipTest("root ignore les droits de fichiers")
        self.provide_backup_secrets()
        locked = []
        for i in range(4):
            old = self.root / f"backups/2020010{i + 1}T000000Z"
            (old / "sub").mkdir(parents=True)
            (old / "sub/f").write_text("x")
            (old / "sub").chmod(0o555)
            locked.append(old / "sub")
        try:
            self.backup(success=False)
            self.assertEqual(self.status()[1:], ["failed", "local_purge", "sent"])
        finally:
            for sub in locked:
                sub.chmod(0o755)


class JournalVocabularyTest(unittest.TestCase):
    """Les producteurs n'écrivent que les codes v2, jamais les anciens libellés."""

    def script(self, name):
        return (REPO / "scripts" / name).read_text(encoding="utf-8")

    def test_backup_script_uses_only_the_closed_codes(self):
        text = self.script("platform-backup.sh")
        self.assertEqual(sorted(set(re.findall(r'^\s*STEP="([^"]+)"', text, re.M))), sorted(STEPS))
        states = set(re.findall(r'S3_STATE="([^"]+)"', text))
        self.assertEqual(states, set(S3_STATES))
        self.assertEqual(re.findall(r'\brecord "([^"]+)"', text).count("ÉCHEC"), 0)
        self.assertEqual(set(re.findall(r'\brecord "([^"]+)"', text)), {"ok", "failed"})

    def test_no_producer_writes_the_old_keys_or_values(self):
        for name in ("platform-backup.sh", "platform-restore-test.sh", "platform-restore.sh"):
            for line in self.script(name).splitlines():
                if "printf" not in line or "image=%s" in line:  # images-status.log : hors lot
                    continue
                self.assertNotRegex(line, r"ensemble=|composant=|etape=|resultat=|SUCCÈS|ÉCHEC", f"{name} : {line}")


class FetchImagesTest(FakeEngine, PlatformCase):
    """platform-fetch.sh list-images / load-image (faux docker et restic)."""

    BACKUP_SECRETS = BackupTest.BACKUP_SECRETS
    provide_backup_secrets = BackupTest.provide_backup_secrets
    REF = IMAGES["ODOO_IMAGE"]

    def setUp(self):
        super().setUp()
        self.provide_fixtures()
        self.provide_backup_secrets()
        self.setup_fake_engine()
        (self.fake / "tags").write_text(f"image:{self.REF}\nplatform\n")

    def fetch(self, *args, success=True):
        return self.run_script("platform-fetch.sh", *args, success=success)

    def test_list_images_shows_only_image_snapshots(self):
        out = self.fetch("list-images").stdout
        self.assertIn(f"image:{self.REF}", out)
        self.assertNotIn("platform", out.split("\n", 2)[2])

    def test_load_image_requires_a_full_local_id(self):
        for bad in ("caddy@sha256:" + "3" * 64, "sha256:abc", "odoo:19"):
            result = self.fetch("load-image", bad, success=False)
            self.assertIn("usage", result.stderr)
        self.assertIn("usage", self.fetch("load-image", success=False).stderr)

    def test_load_image_loads_and_verifies_the_reference(self):
        (self.fake / "absent").write_text("")
        result = self.fetch("load-image", self.REF)
        self.assertIn("chargée et vérifiée", result.stderr)
        self.assertTrue((self.fake / "loaded").exists())

    def test_load_image_is_a_no_op_when_present(self):
        result = self.fetch("load-image", self.REF)
        self.assertIn("déjà présente", result.stderr)
        self.assertNotIn("image load", self.calls())

    def test_load_image_fails_when_the_engine_changes_the_id(self):
        (self.fake / "absent").write_text("")
        self.env["FAKE_LOAD_NOOP"] = "1"
        result = self.fetch("load-image", self.REF, success=False)
        self.assertIn("ne conserve pas l'ID", result.stderr)


class RestorePlanTest(PlatformCase):
    """Restauration, phase plan : lecture seule, cible vierge exigée, sans Docker."""

    def make_set(self, set_id="20261113T020000Z", files=None, manifest_extra=(), with_odoo=True):
        import hashlib
        directory = self.root / "backups" / set_id
        odoo_files = {
            "odoo/globals.sql": "roles", "odoo/db-odoo.sql": "dump",
            "odoo/filestore.tar": "tar", "odoo/addons.tar": "tar",
        } if with_odoo else {}
        files = {
            "secrets.tar": "tar", "platform.env": "".join(f"{k}={v}\n" for k, v in IMAGES.items()),
            **odoo_files,
            **(files or {}),
        }
        for relative, content in files.items():
            path = directory / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(content)
        manifest = [f"id={set_id}", f"platform_root={self.root}",
                    *(["attendu=odoo", "odoo_database=odoo"] if with_odoo else []), *manifest_extra]
        (directory / "manifest.txt").write_text("\n".join(manifest) + "\n")
        sums = [f"{hashlib.sha256(p.read_bytes()).hexdigest()}  ./{p.relative_to(directory)}"
                for p in sorted(directory.rglob("*")) if p.is_file() and p.name != "SHA256SUMS"]
        (directory / "SHA256SUMS").write_text("\n".join(sums) + "\n")
        return set_id

    def plan(self, set_id, success=True):
        return self.run_script("platform-restore.sh", "plan", set_id, success=success)

    def snapshot(self):
        return sorted((str(p.relative_to(self.root)), p.stat().st_size)
                      for p in self.root.rglob("*") if p.is_file())

    def test_arguments_and_phase_are_validated(self):
        result = self.run_script("platform-restore.sh", success=False)
        self.assertIn("usage", result.stderr)
        result = self.run_script("platform-restore.sh", "restore", "latest", success=False)
        self.assertIn("phase inconnue", result.stderr)
        result = self.run_script("platform-restore.sh", "plan", "latest", "--confirm=x", success=False)
        self.assertIn("--confirm ne s'utilise qu'avec apply", result.stderr)
        result = self.run_script("platform-restore.sh", "plan", "latest", success=False)
        self.assertIn("aucun ensemble complet", result.stderr)
        (self.root / "backups/20261113T020000Z.partial").mkdir()
        result = self.plan("20261113T020000Z.partial", success=False)
        self.assertIn("ensemble invalide ou incomplet", result.stderr)

    def test_valid_set_on_blank_target_is_ready_and_writes_nothing(self):
        set_id = self.make_set()
        before = self.snapshot()
        result = self.plan(set_id)
        self.assertIn("empreintes : conformes", result.stderr)
        self.assertIn("PRÊT", result.stderr)
        self.assertIn("Odoo : importer les rôles et la base odoo", result.stderr)
        self.assertIn("--only socle,odoo ", result.stderr)
        # La commande suggérée met la racine entre guillemets (chemins avec espaces).
        self.assertIn('platform-restore.sh "', result.stderr)
        self.assertEqual(self.snapshot(), before)
        self.assertFalse((self.root / "backups/restore-runs.log").exists())

    def test_suggested_apply_keeps_the_given_set_argument(self):
        # Ensemble récupéré de S3 : le dossier s'appelle s3-<id>, l'identifiant est celui du manifeste.
        set_id = self.make_set()
        (self.root / "backups" / set_id).rename(self.root / "backups" / f"s3-{set_id}")
        result = self.plan(f"s3-{set_id}")
        self.assertIn(f"apply s3-{set_id} --only", result.stderr)
        self.assertIn(f"--confirm={set_id}", result.stderr)
        # « latest » est remplacé par l'identifiant, sans surprise si un ensemble plus récent apparaît.
        (self.root / "backups" / f"s3-{set_id}").rename(self.root / "backups" / set_id)
        self.assertIn(f"apply {set_id} --only", self.plan("latest").stderr)

    def test_latest_picks_the_newest_complete_set(self):
        self.make_set("20261101T020000Z")
        self.make_set("20261112T020000Z")
        self.assertIn("20261112T020000Z", self.run_script("platform-restore.sh", "plan", "latest").stderr)

    def test_corrupted_set_is_refused(self):
        set_id = self.make_set()
        (self.root / "backups" / set_id / "odoo/db-odoo.sql").write_text("modifié")
        result = self.plan(set_id, success=False)
        self.assertIn("empreintes invalides", result.stderr)
        self.assertIn("NON PRÊT", result.stderr)

    def test_announced_component_missing_from_set_is_refused(self):
        set_id = self.make_set()
        (self.root / "backups" / set_id / "odoo/filestore.tar").unlink()
        result = self.plan(set_id, success=False)
        self.assertIn("fichier absent ou vide dans l'ensemble : odoo/filestore.tar", result.stderr)

    def test_empty_set_is_refused(self):
        set_id = self.make_set()
        manifest = self.root / "backups" / set_id / "manifest.txt"
        manifest.write_text(f"id={set_id}\nplatform_root={self.root}\n")
        result = self.plan(set_id, success=False)
        self.assertIn("ensemble vide", result.stderr)

    def test_non_blank_target_is_refused(self):
        set_id = self.make_set()
        (self.root / "odoo/postgres/PG_VERSION").write_text("16\n")
        result = self.plan(set_id, success=False)
        self.assertIn("cible non vierge : données PostgreSQL présentes", result.stderr)
        (self.root / "odoo/postgres/PG_VERSION").unlink()
        (self.root / "secrets/odoo/postgres_password").write_text("x")
        result = self.plan(set_id, success=False)
        self.assertIn("cible non vierge : secrets déjà présents", result.stderr)
        (self.root / "secrets/odoo/postgres_password").unlink()
        site = self.root / "wordpress/blog"
        site.mkdir(parents=True)
        (site / "site.env").write_text("WP_SITE=blog\n")
        wp_set = self.make_set("20261114T020000Z", files={
            "wordpress/blog/db.sql": "d", "wordpress/blog/grants.sql": "g",
            "wordpress/blog/html.tar": "t", "wordpress/blog/site.env": "WP_SITE=blog\n",
        }, manifest_extra=["attendu=wordpress:blog"])
        result = self.plan(wp_set, success=False)
        self.assertIn("cible non vierge : site WordPress blog déjà présent", result.stderr)

    def test_backup_secrets_do_not_make_the_target_non_blank(self):
        # secrets/backup sert à récupérer l'ensemble : il doit pouvoir exister.
        (self.root / "secrets/backup/restic_password").write_text("x")
        self.assertIn("PRÊT", self.plan(self.make_set()).stderr)

    def test_set_from_another_root_warns_about_platform_root(self):
        set_id = self.make_set()
        manifest = self.root / "backups" / set_id / "manifest.txt"
        manifest.write_text(manifest.read_text().replace(str(self.root), "/srv/ailleurs"))
        # Empreintes recalculées : le manifeste fait partie de l'ensemble.
        import hashlib
        sums = self.root / "backups" / set_id / "SHA256SUMS"
        sums.write_text("\n".join(
            f"{hashlib.sha256(p.read_bytes()).hexdigest()}  ./{p.relative_to(manifest.parent)}"
            for p in sorted(manifest.parent.rglob("*")) if p.is_file() and p.name != "SHA256SUMS") + "\n")
        result = self.plan(set_id)
        self.assertIn("l'ensemble vient d'une autre racine", result.stderr)
        self.assertIn("PLATFORM_ROOT sera fixé à", result.stderr)

    def test_wordpress_and_couchdb_components_are_checked(self):
        set_id = self.make_set(files={
            "wordpress/blog/db.sql": "d", "wordpress/blog/grants.sql": "g",
            "wordpress/blog/html.tar": "t", "wordpress/blog/site.env": "WP_SITE=blog\n",
            "couchdb/data.tar": "t", "couchdb/local.tar": "t",
        }, manifest_extra=["attendu=wordpress:blog", "attendu=couchdb"])
        result = self.plan(set_id)
        self.assertIn("WordPress blog : créer base", result.stderr)
        self.assertIn("CouchDB : extraire", result.stderr)
        (self.root / "backups" / set_id / "couchdb/local.tar").unlink()
        self.assertIn("couchdb/local.tar", self.plan(set_id, success=False).stderr)


class RestoreApplyTest(FakeEngine, PlatformCase):
    """Phase apply : garde-fous et journal (faux docker : aucune archive n'est extraite)."""

    make_set = RestorePlanTest.make_set
    COUCH = {"couchdb/data.tar": "t", "couchdb/local.tar": "t"}

    def setUp(self):
        super().setUp()
        self.setup_fake_engine()
        self.set_id = self.make_set(files=self.COUCH, manifest_extra=["attendu=couchdb"], with_odoo=False)

    def apply(self, *args, success=True, confirm=True):
        extra = [f"--confirm={self.set_id}"] if confirm else []
        return self.run_script("platform-restore.sh", "apply", self.set_id, *args, *extra, success=success)

    def log_text(self):
        path = self.root / "backups/restore-runs.log"
        return path.read_text() if path.exists() else ""

    def test_only_is_mandatory_and_components_must_exist_and_be_available(self):
        self.assertIn("--only obligatoire", self.apply(success=False).stderr)
        self.assertIn("composant inconnu ou absent", self.apply("--only", "odoo", success=False).stderr)
        self.assertIn("composant inconnu ou absent", self.apply("--only", "nimporte", success=False).stderr)

    def test_confirmation_is_required_and_must_match(self):
        result = self.apply("--only", "socle", confirm=False, success=False)
        self.assertIn(f"--confirm={self.set_id}", result.stderr)
        result = self.run_script("platform-restore.sh", "apply", self.set_id, "--only", "socle",
                                 "--confirm=autre", success=False)
        self.assertIn("confirmation requise", result.stderr)
        self.assertFalse((self.root / "backups/.restored").exists())

    def test_socle_installs_env_keeps_the_previous_one_and_is_idempotent(self):
        previous = (self.root / ".env").read_text()
        result = self.apply("--only", "socle")
        self.assertIn("fichiers en place", result.stderr)
        env = (self.root / ".env").read_text()
        self.assertTrue(env.startswith(f"PLATFORM_ROOT='{self.root}'\n"))
        self.assertIn(f"CADDY_IMAGE={IMAGES['CADDY_IMAGE']}", env)
        self.assertEqual((self.root / ".env.avant-restauration").read_text(), previous)
        self.assertIn("component=socle\tresult=ok", self.log_text())
        self.assertIn(f"{self.set_id}\tsocle\t", (self.root / "backups/.restored").read_text())
        # Aucun service touché : ni compose, ni démarrage, ni arrêt.
        calls = self.calls()
        for forbidden in ("compose", " start ", " stop ", " restart ", " up "):
            self.assertNotIn(forbidden, calls)
        # Deuxième exécution : déjà restauré, rien ne s'écrit.
        again = self.apply("--only", "socle")
        self.assertIn("déjà restauré", again.stderr)
        self.assertIn("rien à faire", again.stderr)
        self.assertEqual(self.log_text().count("component=socle"), 1)

    def test_other_components_need_the_socle_first(self):
        result = self.apply("--only", "couchdb", success=False)
        self.assertIn("le socle (secrets, .env) doit être restauré d'abord", result.stderr)
        self.assertFalse((self.root / "backups/.restore.lock").exists())

    def test_non_blank_component_is_refused_before_any_write(self):
        (self.root / "couchdb/data/_dbs.couch").write_text("x")
        result = self.apply("--only", "socle,couchdb", success=False)
        self.assertIn("cible non vierge : données CouchDB présentes", result.stderr)
        self.assertFalse((self.root / "backups/.restored").exists())
        self.assertEqual((self.root / ".env").read_text().count(IMAGES["CADDY_IMAGE"]), 0)

    def test_failure_is_logged_without_marking_the_component_restored(self):
        self.apply("--only", "socle")
        # Le faux moteur n'extrait rien : les données CouchDB restent absentes.
        result = self.apply("--only", "couchdb", success=False)
        self.assertIn("données absentes après la restauration", result.stderr)
        self.assertIn("component=couchdb\tresult=failed", self.log_text())
        self.assertNotIn("\tcouchdb\t", (self.root / "backups/.restored").read_text())
        self.assertFalse((self.root / "backups/.restore.lock").exists())

    def test_running_restore_blocks_a_second_one(self):
        (self.root / "backups/.restore.lock").mkdir()
        result = self.apply("--only", "socle", success=False)
        self.assertIn("déjà en cours", result.stderr)
        self.assertTrue((self.root / "backups/.restore.lock").exists())

    def test_missing_image_needs_the_explicit_pull_option(self):
        (self.fake / "absent").write_text("")
        # Les références avec digest ne sont plus « présentes » : refus sans --pull-images.
        self.fake_inspect_absent_digests()
        result = self.apply("--only", "socle", success=False)
        self.assertIn("--pull-images", result.stderr)
        result = self.apply("--only", "socle", "--pull-images")
        self.assertIn("téléchargement", result.stderr)
        self.assertIn("pull -q caddy@sha256:", self.calls())

    def fake_inspect_absent_digests(self):
        # CADDY_IMAGE (digest) absent tant qu'il n'a pas été téléchargé.
        script = self.FAKE_DOCKER.replace(
            "case \"$3\" in sha256:*)",
            "case \"$3\" in caddy@sha256:*) [ -f \"$FAKE_DIR/pulled\" ] || exit 1 ;; sha256:*)").replace(
            "info) exit 0 ;;", "info) exit 0 ;;\n\tpull) touch \"$FAKE_DIR/pulled\"; exit 0 ;;")
        (self.fake / "docker").write_text(script)


class RestorePlanImagesTest(FakeEngine, PlatformCase):
    """Phase plan et images à ID local : présente, dans S3, ou bloquante."""

    BACKUP_SECRETS = BackupTest.BACKUP_SECRETS
    provide_backup_secrets = BackupTest.provide_backup_secrets
    make_set = RestorePlanTest.make_set

    def setUp(self):
        super().setUp()
        self.setup_fake_engine()
        (self.fake / "absent").write_text("")
        self.platform_env = "".join(f"{k}={v}\n" for k, v in IMAGES.items()) \
            + "RESTIC_IMAGE=restic/restic@sha256:" + "8" * 64 + "\nBACKUP_S3_REGION=gra\n"

    def plan(self, success):
        set_id = self.make_set(files={"platform.env": self.platform_env})
        return self.run_script("platform-restore.sh", "plan", set_id, success=success)

    def test_image_found_in_s3_is_recoverable(self):
        self.provide_fixtures()  # .env de la cible : images, mais secrets => non vierge
        for path in (self.root / "secrets").rglob("*"):
            if path.is_file():
                path.unlink()
        self.provide_backup_secrets()
        (self.fake / "tags").write_text("".join(f"image:{IMAGES[k]}\n" for k in ("ODOO_IMAGE", "POSTGRES_IMAGE")))
        result = self.plan(success=True)
        self.assertIn("récupérable depuis S3", result.stderr)
        self.assertIn("platform-fetch.sh load-image", result.stderr)
        self.assertIn("PRÊT", result.stderr)

    def test_image_missing_from_s3_blocks(self):
        self.provide_backup_secrets()
        result = self.plan(success=False)
        self.assertIn("ni dans l'ensemble ni dans S3", result.stderr)
        self.assertIn("--images-only", result.stderr)

    def test_unreachable_s3_blocks_with_the_reason(self):
        result = self.plan(success=False)
        self.assertIn("S3 non configuré", result.stderr)

    def test_restic_image_must_be_present_to_query_s3(self):
        self.provide_backup_secrets()
        (self.fake / "docker").write_text(
            self.FAKE_DOCKER.replace('sha256:*) [ ! -f', 'sha256:*|restic/*) [ ! -f'))
        result = self.plan(success=False)
        self.assertIn("RESTIC_IMAGE absente", result.stderr)

    def couchdb_set(self):
        return self.make_set(with_odoo=False, files={
            "platform.env": self.platform_env,
            "couchdb/data.tar": "t", "couchdb/local.tar": "t",
        }, manifest_extra=["attendu=couchdb"])

    def test_suggested_apply_adds_pull_images_when_an_image_must_be_pulled(self):
        set_id = self.couchdb_set()
        (self.fake / "docker").write_text(
            self.FAKE_DOCKER.replace('sha256:*) [ ! -f', 'sha256:*|couchdb@sha256:7*) [ ! -f'))
        result = self.run_script("platform-restore.sh", "plan", set_id)
        self.assertIn(f"--confirm={set_id} --pull-images", result.stderr)

    def test_disk_estimate_says_images_to_fetch_are_not_counted(self):
        set_id = self.couchdb_set()
        result = self.run_script("platform-restore.sh", "plan", set_id)
        self.assertNotIn("taille non comptée", result.stderr)
        (self.fake / "docker").write_text(
            self.FAKE_DOCKER.replace('sha256:*) [ ! -f', 'sha256:*|couchdb@sha256:7*) [ ! -f'))
        result = self.run_script("platform-restore.sh", "plan", set_id)
        self.assertIn("1 image(s) à télécharger ou charger : taille non comptée", result.stderr)

    def test_suggested_apply_has_no_pull_images_when_images_are_present(self):
        set_id = self.couchdb_set()
        result = self.run_script("platform-restore.sh", "plan", set_id)
        self.assertIn(f"--confirm={set_id}\n", result.stderr)
        self.assertNotIn("--confirm=" + set_id + " --pull-images", result.stderr)

    def wordpress_set(self, site_env):
        return self.make_set(with_odoo=False, files={
            "platform.env": self.platform_env,
            "wordpress/blog/db.sql": "d", "wordpress/blog/grants.sql": "g",
            "wordpress/blog/html.tar": "t", "wordpress/blog/site.env": site_env,
        }, manifest_extra=["attendu=wordpress:blog"])

    def test_site_image_override_is_checked(self):
        site_image = "wordpress@sha256:" + "9" * 64
        set_id = self.wordpress_set(f"WP_SITE=blog\nWORDPRESS_IMAGE={site_image}\n")
        (self.fake / "docker").write_text(
            self.FAKE_DOCKER.replace('sha256:*) [ ! -f', 'sha256:*|wordpress@sha256:9*) [ ! -f'))
        result = self.run_script("platform-restore.sh", "plan", set_id, "--only", "wordpress:blog")
        self.assertIn("image WORDPRESS_IMAGE (site blog) absente", result.stderr)
        self.assertIn(site_image, result.stderr)
        self.assertIn("--pull-images", result.stderr)

    def test_site_without_override_adds_no_image(self):
        set_id = self.wordpress_set("WP_SITE=blog\nWORDPRESS_IMAGE=\n")
        result = self.run_script("platform-restore.sh", "plan", set_id, "--only", "wordpress:blog")
        self.assertNotIn("(site blog)", result.stderr)
        self.assertIn("PRÊT", result.stderr)


class RestoreApplyOdooTest(FakeEngine, PlatformCase):
    """apply --only odoo : PostgreSQL jetable, import, contrôles, puis déplacement (faux docker)."""

    make_set = RestorePlanTest.make_set
    # Complète le faux docker : conteneur jetable, psql, contrôle des fichiers joints, déplacement.
    FAKE_ODOO = r"""
	run)
		# L'image PostgreSQL crée une base du nom de POSTGRES_USER si POSTGRES_DB n'est pas fixé :
		# l'import d'un dump --create échoue alors (« database already exists »).
		case " $* " in *" -d "*) case "$*" in *POSTGRES_DB=postgres*) ;; *) touch "$FAKE_DIR/db-preexists" ;; esac ;; esac
		case "$*" in *"/list:ro"*) echo "${FAKE_ATTACH:-2 0}" ;; esac
		case "$*" in *rmdir*)
			prev=""; last=""
			for a in "$@"; do prev="$last"; last="$a"; done
			host=""
			while [ $# -gt 0 ]; do [ "$1" = -v ] && case "$2" in *:/platform) host="${2%:/platform}" ;; esac; shift; done
			mkdir -p "$host${last#/platform}"
			case "$last" in */odoo/postgres) touch "$host${last#/platform}/PG_VERSION" ;; esac ;;
		esac
		exit 0 ;;
	exec)
		case " $* " in *" -i "*) echo "STDIN $(head -c 12)" >> "$FAKE_DIR/calls.log" ;; esac
		case "$*" in
			*pg_isready*) exit 0 ;;
			*"count(*)"*) echo "${FAKE_MODULES:-3}"; exit 0 ;;
			*store_fname*) cat "$FAKE_DIR/attachments" 2> /dev/null; exit 0 ;;
			*ON_ERROR_STOP*)
				[ ! -f "$FAKE_DIR/db-preexists" ] || { echo 'ERROR:  database "odoo" already exists' >&2; exit 3; }
				exit 0 ;;
			*"-d postgres"*) [ -f "$FAKE_DIR/globals.out" ] && cat "$FAKE_DIR/globals.out"; exit 0 ;;
		esac
		exit 0 ;;
	stop | rm) exit 0 ;;
"""

    def setUp(self):
        super().setUp()
        self.setup_fake_engine()
        script = self.FAKE_DOCKER.replace("\tcompose)", self.FAKE_ODOO + "\tcompose)", 1)
        (self.fake / "docker").write_text(script)
        (self.fake / "attachments").write_text("ab/ab12\ncd/cd34\n")
        self.set_id = self.make_set(files={"odoo/db-second.sql": "dump2"}, manifest_extra=["odoo_database=second"])
        # Le socle est déjà restauré (le faux moteur n'extrait aucune archive) : secret et témoin en place.
        (self.root / "secrets/odoo").mkdir(parents=True, exist_ok=True)
        (self.root / "secrets/odoo/postgres_password").write_text("x\n")
        (self.root / "backups").mkdir(exist_ok=True)
        (self.root / "backups/.restored").write_text("20261001T000000Z\tsocle\t2026-10-01T00:00:00Z\n")

    def apply(self, *components, success=True):
        return self.run_script("platform-restore.sh", "apply", self.set_id, "--only", ",".join(components),
                               f"--confirm={self.set_id}", success=success)

    def log_text(self):
        path = self.root / "backups/restore-runs.log"
        return path.read_text() if path.exists() else ""

    def test_odoo_is_restored_in_a_throwaway_postgres_then_moved_in_place(self):
        result = self.apply("odoo")
        self.assertIn("Odoo : rôles", result.stderr)
        self.assertIn("component=odoo\tresult=ok", self.log_text())
        self.assertIn(f"{self.set_id}\todoo\t", (self.root / "backups/.restored").read_text())
        self.assertTrue((self.root / "odoo/postgres/PG_VERSION").exists())
        calls = self.calls()
        # PostgreSQL jetable : sans réseau, avec l'utilisateur et le secret de l'ensemble, jamais par Compose.
        self.assertRegex(calls, r"run -d .*--network none .*POSTGRES_USER=odoo")
        # Même réglage que le Compose : aucune base du nom de l'utilisateur n'est créée à l'avance.
        self.assertIn("POSTGRES_DB=postgres", calls)
        self.assertNotIn("compose", calls)
        # Rôles, puis chaque base, dans l'ordre ; puis arrêt et suppression du conteneur.
        self.assertLess(calls.index("STDIN roles"), calls.index("STDIN dump"))
        self.assertIn("STDIN dump2", calls)
        self.assertLess(calls.index("STDIN dump2"), calls.index("\nstop "))
        self.assertLess(calls.index("\nstop "), calls.index("\nrm "))

    def test_role_already_exists_for_the_postgres_user_is_tolerated(self):
        (self.fake / "globals.out").write_text('ERROR:  role "odoo" already exists\n')
        self.apply("odoo")
        self.assertIn("component=odoo\tresult=ok", self.log_text())

    def test_other_role_error_fails_without_placing_anything(self):
        (self.fake / "globals.out").write_text('ERROR:  syntax error at or near "ROLE"\n')
        result = self.apply("odoo", success=False)
        self.assertIn("import des rôles en erreur", result.stderr)
        self.assertIn("component=odoo\tresult=failed", self.log_text())
        self.assertFalse((self.root / "odoo/postgres/PG_VERSION").exists())
        self.assertNotIn("\todoo\t", (self.root / "backups/.restored").read_text())
        # Le conteneur jetable est supprimé même en cas d'échec.
        self.assertIn("\nrm ", self.calls())

    def test_database_without_installed_modules_is_refused(self):
        self.env["FAKE_MODULES"] = "0"
        result = self.apply("odoo", success=False)
        self.assertIn("aucun module installé", result.stderr)
        self.assertFalse((self.root / "odoo/postgres/PG_VERSION").exists())

    def test_missing_attachments_are_refused(self):
        self.env["FAKE_ATTACH"] = "5 2"
        result = self.apply("odoo", success=False)
        self.assertIn("2/5 fichiers joints absents du filestore", result.stderr)
        self.assertFalse((self.root / "odoo/postgres/PG_VERSION").exists())
        self.assertIn("component=odoo\tresult=failed", self.log_text())

    def test_non_blank_filestore_or_addons_is_refused_before_any_write(self):
        (self.root / "odoo/filestore/x").write_text("x")
        result = self.apply("odoo", success=False)
        self.assertIn(f"cible non vierge : {self.root}/odoo/filestore n'est pas vide", result.stderr)
        (self.root / "odoo/filestore/x").unlink()
        (self.root / "odoo/addons/y").write_text("y")
        result = self.apply("odoo", success=False)
        self.assertIn(f"cible non vierge : {self.root}/odoo/addons n'est pas vide", result.stderr)
        self.assertNotIn("\todoo\t", (self.root / "backups/.restored").read_text())
        self.assertNotIn("run -d", self.calls())

    def test_odoo_needs_the_socle_first(self):
        (self.root / "backups/.restored").unlink()
        result = self.apply("odoo", success=False)
        self.assertIn("le socle (secrets, .env) doit être restauré d'abord", result.stderr)


class RestoreApplyWordPressTest(FakeEngine, PlatformCase):
    """apply --only wordpress:<site> : MariaDB jetable commune, import par site, puis déplacement (faux docker)."""

    make_set = RestorePlanTest.make_set
    FAKE_WP = r"""
	run)
		case "$*" in *rmdir*)
			last=""
			for a in "$@"; do last="$a"; done
			host=""
			while [ $# -gt 0 ]; do [ "$1" = -v ] && case "$2" in *:/platform) host="${2%:/platform}" ;; esac; shift; done
			mkdir -p "$host${last#/platform}"
			case "$last" in */mariadb/data) touch "$host${last#/platform}/ibdata1" ;; esac ;;
		esac
		exit 0 ;;
	exec)
		case "$*" in
			*mariadb-admin*) exit 0 ;;
			*information_schema*) echo "${FAKE_TABLES:-40}"; exit 0 ;;
			*siteurl*) echo "${FAKE_SITEURL-http://blog.test/}"; exit 0 ;;
			*"-e MYSQL_PWD"*) [ -z "$FAKE_IMPORT_FAIL" ] || exit 1 ;;
		esac
		case " $* " in *" -i "*) echo "STDIN $(head -c 12)" >> "$FAKE_DIR/calls.log" ;; esac
		exit 0 ;;
	stop | rm) exit 0 ;;
"""

    def site_files(self, site, extra_env=""):
        return {
            f"wordpress/{site}/db.sql": f"dumpdata-{site}", f"wordpress/{site}/grants.sql": f"grants-{site}",
            f"wordpress/{site}/html.tar": "tar",
            f"wordpress/{site}/site.env": (f"WP_SITE={site}\nWP_DB_NAME=wp_{site}\nWP_DB_USER=wp_{site}\n"
                                          f"WP_TABLE_PREFIX=wp_\nWP_DOMAINS={site}.test\n{extra_env}"),
        }

    def setUp(self):
        super().setUp()
        self.setup_fake_engine()
        script = self.FAKE_DOCKER.replace("\tcompose)", self.FAKE_WP + "\tcompose)", 1)
        (self.fake / "docker").write_text(script)
        self.set_id = self.make_set(with_odoo=False, files=self.site_files("blog"),
                                    manifest_extra=["attendu=wordpress:blog"])
        # Le socle est déjà restauré (le faux moteur n'extrait aucune archive) : secrets et témoin en place.
        for relative in ("secrets/mariadb/root_password", "secrets/wordpress/blog/db_password"):
            (self.root / relative).parent.mkdir(parents=True, exist_ok=True)
            (self.root / relative).write_text("x\n")
        (self.root / "backups").mkdir(exist_ok=True)
        (self.root / "backups/.restored").write_text("20261001T000000Z\tsocle\t2026-10-01T00:00:00Z\n")

    def apply(self, *components, success=True):
        return self.run_script("platform-restore.sh", "apply", self.set_id, "--only", ",".join(components),
                               f"--confirm={self.set_id}", success=success)

    def log_text(self):
        path = self.root / "backups/restore-runs.log"
        return path.read_text() if path.exists() else ""

    def assertNothingPlaced(self):
        self.assertFalse((self.root / "mariadb/data/ibdata1").exists())
        self.assertFalse((self.root / "wordpress/blog/site.env").exists())
        self.assertNotIn("wordpress:blog", (self.root / "backups/.restored").read_text())

    def test_site_is_restored_in_a_throwaway_mariadb_then_moved_in_place(self):
        result = self.apply("wordpress:blog")
        self.assertIn("WordPress blog : 40 tables, siteurl http://blog.test/", result.stderr)
        self.assertIn("component=wordpress:blog\tresult=ok", self.log_text())
        self.assertIn(f"{self.set_id}\twordpress:blog\t", (self.root / "backups/.restored").read_text())
        self.assertTrue((self.root / "mariadb/data/ibdata1").exists())
        self.assertTrue((self.root / "wordpress/blog/html").is_dir())
        self.assertIn("WP_DB_NAME=wp_blog", (self.root / "wordpress/blog/site.env").read_text())
        calls = self.calls()
        # MariaDB jetable : sans réseau, mot de passe root du secret restauré, jamais par Compose.
        self.assertRegex(calls, r"run -d .*--network none .*MARIADB_ROOT_PASSWORD_FILE=")
        self.assertNotIn("compose", calls)
        # Base, puis utilisateur et droits de la production, puis import avec les seuls droits du site.
        self.assertLess(calls.index("STDIN CREATE DATA"), calls.index("STDIN grants-blo"))
        self.assertLess(calls.index("STDIN grants-blo"), calls.index("STDIN dumpdata-bl"))
        self.assertIn("-e MYSQL_PWD", calls)
        self.assertLess(calls.index("STDIN dumpdata-bl"), calls.index("\nstop "))
        self.assertLess(calls.index("\nstop "), calls.index("\nrm "))

    def test_empty_database_is_refused_without_placing_anything(self):
        self.env["FAKE_TABLES"] = "0"
        result = self.apply("wordpress:blog", success=False)
        self.assertIn("aucune table", result.stderr)
        self.assertIn("component=wordpress:blog\tresult=failed", self.log_text())
        self.assertNothingPlaced()
        self.assertIn("\nrm ", self.calls())

    def test_missing_siteurl_is_refused_without_placing_anything(self):
        self.env["FAKE_SITEURL"] = ""
        result = self.apply("wordpress:blog", success=False)
        self.assertIn("option siteurl absente", result.stderr)
        self.assertNothingPlaced()

    def test_import_error_with_the_site_user_fails_without_placing_anything(self):
        self.env["FAKE_IMPORT_FAIL"] = "1"
        result = self.apply("wordpress:blog", success=False)
        self.assertIn("WordPress blog : import SQL en erreur", result.stderr)
        self.assertNothingPlaced()

    def test_initialised_mariadb_is_refused_before_any_write(self):
        (self.root / "mariadb/data/ibdata1").write_text("x")
        result = self.apply("wordpress:blog", success=False)
        self.assertIn("MariaDB déjà initialisée", result.stderr)
        self.assertIn("wordpress.sh import", result.stderr)
        self.assertNotIn("run -d", self.calls())

    def test_all_sites_share_one_throwaway_mariadb(self):
        self.set_id = self.make_set("20261120T020000Z", with_odoo=False, files={
            **self.site_files("blog"), **self.site_files("shop")},
            manifest_extra=["attendu=wordpress:blog", "attendu=wordpress:shop"])
        (self.root / "secrets/wordpress/shop").mkdir(parents=True)
        (self.root / "secrets/wordpress/shop/db_password").write_text("x\n")
        self.apply("wordpress:blog", "wordpress:shop")
        calls = self.calls()
        self.assertEqual(calls.count("run -d"), 1)
        for site in ("blog", "shop"):
            self.assertTrue((self.root / f"wordpress/{site}/site.env").exists())
            self.assertIn(f"\twordpress:{site}\t", (self.root / "backups/.restored").read_text())
            self.assertIn(f"component=wordpress:{site}\tresult=ok", self.log_text())
        self.assertLess(calls.index("STDIN dumpdata-bl"), calls.index("STDIN dumpdata-sh"))

    def test_plan_warns_when_only_some_sites_are_selected(self):
        self.set_id = self.make_set("20261120T020000Z", with_odoo=False, files={
            **self.site_files("blog"), **self.site_files("shop")},
            manifest_extra=["attendu=wordpress:blog", "attendu=wordpress:shop"])
        result = self.run_script("platform-restore.sh", "plan", self.set_id, "--only", "wordpress:blog")
        self.assertIn("attention : MariaDB n'est restaurée qu'une fois", result.stderr)
        self.assertIn("shop", result.stderr)

    def test_own_image_of_a_site_is_loaded_by_apply(self):
        self.set_id = self.make_set("20261121T020000Z", with_odoo=False, manifest_extra=["attendu=wordpress:blog"],
                                    files=self.site_files("blog", "WORDPRESS_IMAGE=wordpress@sha256:" + "9" * 64 + "\n"))
        result = self.apply("wordpress:blog")
        self.assertIn("image WORDPRESS_IMAGE:blog : présente", result.stderr)
        self.assertIn("image inspect wordpress@sha256:" + "9" * 64, self.calls())

    def test_wordpress_needs_the_socle_first(self):
        (self.root / "backups/.restored").unlink()
        result = self.apply("wordpress:blog", success=False)
        self.assertIn("le socle (secrets, .env) doit être restauré d'abord", result.stderr)


class RecoveredPlatform(FakeEngine, PlatformCase):
    """Racine restaurée avec un faux docker : socle commun des phases start et stop."""

    make_set = RestorePlanTest.make_set
    FAKE_START = r"""
	network)
		case "$2" in inspect) case "$*" in *-db) echo "bridge true" ;; *) echo "bridge false" ;; esac; exit 0 ;; esac
		exit 0 ;;
	ps)
		filter=""
		for a in "$@"; do case "$a" in name=*) filter="${a#name=^}" ;; esac; done
		[ -n "$FAKE_RUNNING" ] || exit 0
		out="$(echo "$FAKE_RUNNING" | grep "^$filter" || true)"
		# Un projet arrêté par « down » ne figure plus parmi les conteneurs en marche.
		if [ -f "$FAKE_DIR/downed" ]; then out="$(echo "$out" | grep -v -f "$FAKE_DIR/downed" || true)"; fi
		[ -z "$out" ] || echo "$out"
		exit 0 ;;
	compose)
		case " $* " in *" up "*) echo "CADDYFILE=${CADDYFILE:-}" >> "$FAKE_DIR/env.log"; [ -z "$FAKE_UP_FAIL" ] || exit 1; exit 0 ;; esac
		case " $* " in *" down "*)
			[ -z "$FAKE_DOWN_FAIL" ] || exit 1
			proj=""; prev=""
			for a in "$@"; do [ "$prev" = --project-name ] && proj="$a"; prev="$a"; done
			echo "^${proj}-" >> "$FAKE_DIR/downed"; exit 0 ;; esac
"""
    CADDYFILE = "{\n\temail ops@example.org\n}\n\nexemple.be, www.exemple.be {\n\treverse_proxy odoo-app:8069\n}\n\nimport /etc/caddy/sites/*.caddy\n"

    def setUp(self):
        super().setUp()
        self.setup_fake_engine()
        script = self.FAKE_DOCKER.replace("\tcompose)\n", self.FAKE_START, 1)
        (self.fake / "docker").write_text(script)
        self.provide_fixtures()
        self.set_id = self.make_set(files={
            "couchdb/data.tar": "t", "couchdb/local.tar": "t",
            "wordpress/blog/db.sql": "d", "wordpress/blog/grants.sql": "g",
            "wordpress/blog/html.tar": "t", "wordpress/blog/site.env": "WP_SITE=blog\n",
        }, manifest_extra=["attendu=couchdb", "attendu=wordpress:blog"])
        (self.root / "wordpress/blog").mkdir(parents=True)
        (self.root / "wordpress/blog/site.env").write_text("WP_SITE=blog\n")
        (self.root / "caddy/Caddyfile").write_text(self.CADDYFILE)
        (self.root / "caddy/sites/blog.caddy").write_text("blog.exemple.be {\n\treverse_proxy wp-blog:80\n}\n")
        (self.root / "backups").mkdir(exist_ok=True)
        self.mark("socle", "odoo", "couchdb", "wordpress:blog")

    def mark(self, *components):
        with (self.root / "backups/.restored").open("a") as stream:
            for component in components:
                stream.write(f"{self.set_id}\t{component}\t2026-12-01T00:00:00Z\n")



class RestoreStartTest(RecoveredPlatform):
    """Phase start : démarrage ordonné des composants restaurés (faux docker, aucun moteur)."""

    def start(self, *components, success=True, confirm=True, options=()):
        extra = [f"--confirm={self.set_id}"] if confirm else []
        return self.run_script("platform-restore.sh", "start", self.set_id, "--only", ",".join(components),
                               *extra, *options, success=success)

    def ups(self):
        return [line for line in self.calls().splitlines() if " up -d --wait" in line]

    def test_components_start_in_order_with_mariadb_before_the_sites_and_caddy_last(self):
        result = self.start("caddy", "couchdb", "odoo", "wordpress:blog", options=["--local-tls"])
        projects = [line.split("--project-name ")[1].split()[0] for line in self.ups()]
        self.assertEqual(projects, ["odoo-vps-mariadb", "odoo-vps-wp-blog", "odoo-vps-odoo",
                                    "odoo-vps-couchdb", "odoo-vps-caddy"])
        self.assertIn("component=start:odoo\tresult=ok", (self.root / "backups/restore-runs.log").read_text())
        self.assertIn("phase verify", result.stderr)
        calls = self.calls()
        self.assertNotIn("pull", calls)

    def test_networks_are_ensured_before_anything_starts(self):
        self.start("odoo")
        calls = self.calls()
        self.assertLess(calls.index("network inspect"), calls.index(" up -d --wait"))

    def test_only_and_confirm_are_mandatory(self):
        result = self.run_script("platform-restore.sh", "start", self.set_id, success=False)
        self.assertIn("--only obligatoire avec start", result.stderr)
        result = self.start("odoo", confirm=False, success=False)
        self.assertIn(f"--confirm={self.set_id}", result.stderr)
        self.assertEqual(self.ups(), [])

    def test_unknown_component_is_refused(self):
        result = self.start("nimporte", success=False)
        self.assertIn("composant inconnu", result.stderr)
        self.assertEqual(self.ups(), [])

    def test_component_not_restored_from_this_set_is_refused(self):
        (self.root / "backups/.restored").write_text(f"{self.set_id}\tsocle\t2026-12-01T00:00:00Z\n")
        result = self.start("odoo", success=False)
        self.assertIn("odoo n'a pas été restauré depuis cet ensemble", result.stderr)
        self.assertEqual(self.ups(), [])

    def test_component_already_running_is_refused(self):
        self.env["FAKE_RUNNING"] = "odoo-vps-odoo-odoo-1"
        result = self.start("odoo", success=False)
        self.assertIn("déjà en marche", result.stderr)
        self.assertEqual(self.ups(), [])

    def test_running_mariadb_is_reused_for_another_site(self):
        self.env["FAKE_RUNNING"] = "odoo-vps-mariadb-mariadb-1"
        self.start("wordpress:blog")
        projects = [line.split("--project-name ")[1].split()[0] for line in self.ups()]
        self.assertEqual(projects, ["odoo-vps-wp-blog"])

    def test_caddy_shows_the_production_domains_before_starting(self):
        result = self.start("caddy", options=["--certificats-reels"])
        self.assertIn("exemple.be", result.stderr)
        self.assertIn("www.exemple.be", result.stderr)
        self.assertIn("blog.exemple.be", result.stderr)
        self.assertIn("vrais certificats", result.stderr)

    def test_caddy_requires_an_explicit_certificate_choice(self):
        result = self.start("caddy", success=False)
        self.assertIn("--local-tls", result.stderr)
        self.assertIn("--certificats-reels", result.stderr)
        self.assertIn("exemple.be", result.stderr)
        self.assertEqual(self.ups(), [])
        self.assertFalse((self.root / "caddy/Caddyfile.local-tls").exists())

    def test_the_two_certificate_options_are_exclusive_and_only_for_caddy(self):
        result = self.start("caddy", options=["--local-tls", "--certificats-reels"], success=False)
        self.assertIn("--local-tls ou --certificats-reels", result.stderr)
        result = self.start("odoo", options=["--local-tls"], success=False)
        self.assertIn("ne concernent que caddy", result.stderr)
        self.assertEqual(self.ups(), [])
        result = self.run_script("platform-restore.sh", "plan", self.set_id, "--local-tls", success=False)
        self.assertIn("--local-tls ne s'utilise qu'avec start", result.stderr)

    def test_local_tls_adds_local_certs_to_the_existing_global_block_without_touching_the_original(self):
        result = self.start("caddy", options=["--local-tls"])
        generated = (self.root / "caddy/Caddyfile.local-tls").read_text()
        self.assertEqual(generated, self.CADDYFILE.replace("{\n\temail", "{\n\tlocal_certs\n\temail", 1))
        self.assertEqual((self.root / "caddy/Caddyfile").read_text(), self.CADDYFILE)
        self.assertEqual(generated.count("local_certs"), 1)
        self.assertIn("aucune demande ACME", result.stderr)
        self.assertEqual((self.fake / "env.log").read_text().strip(), f"CADDYFILE={self.root}/caddy/Caddyfile.local-tls")

    def test_local_tls_creates_a_global_block_when_there_is_none(self):
        (self.root / "caddy/Caddyfile").write_text("# production\n\nexemple.be {\n\treverse_proxy odoo-app:8069\n}\n")
        self.start("caddy", options=["--local-tls"])
        self.assertEqual((self.root / "caddy/Caddyfile.local-tls").read_text(),
                         "# production\n\n{\n\tlocal_certs\n}\n\nexemple.be {\n\treverse_proxy odoo-app:8069\n}\n")

    def test_local_tls_does_not_duplicate_an_existing_local_certs(self):
        (self.root / "caddy/Caddyfile").write_text("{\n\tlocal_certs\n}\n\nexemple.be {\n}\n")
        self.start("caddy", options=["--local-tls"])
        self.assertEqual((self.root / "caddy/Caddyfile.local-tls").read_text().count("local_certs"), 1)

    def test_real_certificates_use_the_restored_caddyfile_and_leave_no_generated_file(self):
        self.env["CADDYFILE"] = "/ailleurs/Caddyfile"
        result = self.start("caddy", options=["--certificats-reels"])
        self.assertEqual((self.fake / "env.log").read_text().strip(), "CADDYFILE=")
        self.assertFalse((self.root / "caddy/Caddyfile.local-tls").exists())
        self.assertIn("vrais certificats", result.stderr)

    def test_caddy_compose_takes_its_caddyfile_from_the_variable_and_defaults_to_the_restored_one(self):
        text = (REPO / "platform/caddy/compose.yaml").read_text()
        self.assertIn("${CADDYFILE:-${PLATFORM_ROOT}/caddy/Caddyfile}", text)

    def test_start_failure_is_recorded_and_reported(self):
        self.env["FAKE_UP_FAIL"] = "1"
        result = self.start("odoo", success=False)
        self.assertIn("démarrage de odoo en échec", result.stderr)
        self.assertIn("component=start:odoo\tresult=failed", (self.root / "backups/restore-runs.log").read_text())


class RestoreStopTest(RecoveredPlatform):
    """Phase stop : arrêt ordonné des composants restaurés (faux docker, aucun moteur)."""

    RUNNING = "\n".join([
        "odoo-vps-caddy-caddy-1 Up 1 minute",
        "odoo-vps-couchdb-couchdb-1 Up 2 minutes (healthy)",
        "odoo-vps-odoo-odoo-1 Up 2 minutes",
        "odoo-vps-odoo-postgres-1 Up 3 minutes (healthy)",
        "odoo-vps-wp-blog-wordpress-1 Up 3 minutes (healthy)",
        "odoo-vps-mariadb-mariadb-1 Up 4 minutes (healthy)",
    ])
    ALL = ("caddy", "couchdb", "odoo", "wordpress:blog")

    def setUp(self):
        super().setUp()
        self.env["FAKE_RUNNING"] = self.RUNNING

    def stop(self, *components, success=True, confirm=True, options=()):
        extra = [f"--confirm={self.set_id}"] if confirm else []
        return self.run_script("platform-restore.sh", "stop", self.set_id, "--only", ",".join(components),
                               *extra, *options, success=success)

    def downs(self):
        return [line.split("--project-name ")[1].split()[0] for line in self.calls().splitlines() if " down" in line]

    def journal(self):
        path = self.root / "backups/restore-runs.log"
        return path.read_text() if path.exists() else ""

    def test_components_stop_in_reverse_start_order_and_mariadb_goes_last(self):
        result = self.stop(*self.ALL)
        self.assertEqual(self.downs(), ["odoo-vps-caddy", "odoo-vps-couchdb", "odoo-vps-odoo",
                                        "odoo-vps-wp-blog", "odoo-vps-mariadb"])
        for label in ("caddy", "couchdb", "odoo", "wp-blog", "mariadb"):
            self.assertIn(f"component=stop:{label}\tresult=ok", self.journal())
        self.assertIn("composants arrêtés", result.stderr)

    def test_stop_never_removes_volumes_or_images(self):
        self.stop(*self.ALL)
        calls = self.calls()
        for line in calls.splitlines():
            if " down" in line:
                self.assertNotIn(" -v", line)
                self.assertNotIn("--volumes", line)
                self.assertNotIn("--rmi", line)
        self.assertNotIn("rmi", calls)

    def test_only_and_confirm_are_mandatory(self):
        result = self.run_script("platform-restore.sh", "stop", self.set_id, success=False)
        self.assertIn("--only obligatoire avec stop", result.stderr)
        result = self.stop("odoo", confirm=False, success=False)
        self.assertIn(f"--confirm={self.set_id}", result.stderr)
        self.assertEqual(self.downs(), [])

    def test_unknown_component_is_refused_and_mariadb_cannot_be_named(self):
        for name in ("nimporte", "mariadb"):
            result = self.stop(name, success=False)
            self.assertIn("composant inconnu", result.stderr)
        self.assertEqual(self.downs(), [])

    def test_component_not_restored_from_this_set_is_refused_which_protects_a_real_server(self):
        (self.root / "backups/.restored").unlink()
        result = self.stop("odoo", "caddy", success=False)
        self.assertIn("odoo n'a pas été restauré depuis cet ensemble", result.stderr)
        self.assertEqual(self.downs(), [])
        self.mark("odoo")
        result = self.stop("caddy", success=False)
        self.assertIn("le socle n'a pas été restauré", result.stderr)
        self.assertEqual(self.downs(), [])

    def test_a_component_already_stopped_is_reported_and_not_an_error(self):
        self.env["FAKE_RUNNING"] = self.RUNNING.replace("odoo-vps-odoo-odoo-1 Up 2 minutes", "").replace(
            "odoo-vps-odoo-postgres-1 Up 3 minutes (healthy)", "")
        result = self.stop("odoo", "couchdb")
        self.assertIn("odoo : déjà arrêté", result.stderr)
        self.assertEqual(self.downs(), ["odoo-vps-couchdb"])
        self.assertNotIn("stop:odoo", self.journal())

    def test_stopping_twice_is_idempotent(self):
        self.stop("odoo")
        result = self.stop("odoo")
        self.assertIn("odoo : déjà arrêté", result.stderr)
        self.assertEqual(self.downs(), ["odoo-vps-odoo"])

    def test_mariadb_is_kept_while_another_wordpress_site_still_runs(self):
        self.env["FAKE_RUNNING"] = self.RUNNING + "\nodoo-vps-wp-autre-wordpress-1 Up 3 minutes (healthy)"
        self.stop("wordpress:blog")
        self.assertEqual(self.downs(), ["odoo-vps-wp-blog"])

    def test_mariadb_is_left_alone_when_no_wordpress_site_is_stopped(self):
        self.stop("odoo", "couchdb")
        self.assertNotIn("odoo-vps-mariadb", self.downs())

    def test_a_failing_down_is_recorded_and_reported(self):
        self.env["FAKE_DOWN_FAIL"] = "1"
        result = self.stop("odoo", success=False)
        self.assertIn("arrêt de odoo en échec", result.stderr)
        self.assertIn("component=stop:odoo\tresult=failed", self.journal())

    def test_certificate_options_stay_start_only(self):
        result = self.stop("caddy", options=["--local-tls"], success=False)
        self.assertIn("ne s'utilise qu'avec start", result.stderr)

    def test_stop_leaves_the_restored_files_untouched(self):
        before = sorted(str(p.relative_to(self.root)) for p in self.root.rglob("*") if p.is_file() and p.name != "restore-runs.log")
        self.stop(*self.ALL)
        after = sorted(str(p.relative_to(self.root)) for p in self.root.rglob("*") if p.is_file() and p.name != "restore-runs.log")
        self.assertEqual(after, before)


class RestoreVerifyTest(FakeEngine, PlatformCase):
    """Phase verify : conteneurs en marche et une requête HTTP par composant (faux docker, aucun moteur)."""

    make_set = RestorePlanTest.make_set
    FAKE_VERIFY = r"""
	ps)
		filter=""
		for a in "$@"; do case "$a" in name=*) filter="${a#name=^}" ;; esac; done
		echo "$FAKE_RUNNING" | grep "^$filter" || true
		exit 0 ;;
	inspect) echo "172.20.0.2"; exit 0 ;;
	run)
		# Sonde : l'état HTTP est lu dans $FAKE_DIR/http (« motif code »), 404 sinon.
		while read -r pattern code; do
			# Comme wget : hors 2xx, la réponse est affichée mais le code de sortie est 8.
			case "$*" in *"$pattern"*) echo "  HTTP/1.1 $code X"; case "$code" in 2*) exit 0 ;; *) exit 8 ;; esac ;; esac
		done < "$FAKE_DIR/http"
		echo "  HTTP/1.1 404 Not Found"
		exit 8 ;;
"""
    RUNNING = "\n".join([
        "odoo-vps-odoo-odoo-1 Up 2 minutes",
        "odoo-vps-odoo-postgres-1 Up 3 minutes (healthy)",
        "odoo-vps-couchdb-couchdb-1 Up 2 minutes (healthy)",
        "odoo-vps-wp-blog-wordpress-1 Up 3 minutes (healthy)",
    ])
    HTTP = ("odoo-app:8069/web/health 200\nodoo-app:8069/web/login 200\n"
            "couchdb-app:5984/_up 401\nwp-blog/wp-login.php 200\n")

    def setUp(self):
        super().setUp()
        self.setup_fake_engine()
        script = self.FAKE_DOCKER.replace("\tcompose)\n", self.FAKE_VERIFY + "\tcompose)\n", 1)
        (self.fake / "docker").write_text(script)
        (self.fake / "http").write_text(self.HTTP)
        self.env["FAKE_RUNNING"] = self.RUNNING
        self.env["VERIFY_RETRY_DELAY"] = "0"
        self.provide_fixtures()
        self.set_id = self.make_set(files={
            "couchdb/data.tar": "t", "couchdb/local.tar": "t",
            "wordpress/blog/db.sql": "d", "wordpress/blog/grants.sql": "g",
            "wordpress/blog/html.tar": "t", "wordpress/blog/site.env": "WP_SITE=blog\n",
        }, manifest_extra=["attendu=couchdb", "attendu=wordpress:blog"])
        (self.root / "wordpress/blog").mkdir(parents=True)
        (self.root / "wordpress/blog/site.env").write_text("WP_SITE=blog\nWP_DOMAINS=blog.exemple.be www.blog.exemple.be\n")

    ALL = ("odoo", "couchdb", "wordpress:blog")

    def verify(self, *components, success=True):
        args = ["--only", ",".join(components)] if components else []
        return self.run_script("platform-restore.sh", "verify", self.set_id, *args, success=success)

    def journal(self):
        path = self.root / "backups/restore-runs.log"
        return path.read_text() if path.exists() else ""

    def test_everything_up_and_answering_passes_and_is_journaled(self):
        result = self.verify(*self.ALL)
        for component in self.ALL:
            self.assertIn(f"component=verify:{component}\tresult=ok", self.journal())
        self.assertIn("tout est conforme", result.stderr)
        calls = self.calls()
        # Sonde sur le réseau proxy (sans Caddy ni DNS), sans téléchargement, avec le domaine du site.
        self.assertRegex(calls, r"run --rm --pull never --network odoo-vps-proxy --entrypoint wget")
        self.assertIn("Host: blog.exemple.be", calls)
        self.assertIn("X-Forwarded-Proto: https", calls)
        self.assertNotIn("pull ", calls.replace("--pull never", ""))

    def test_failing_http_check_is_reported_but_other_components_are_still_checked(self):
        (self.fake / "http").write_text(self.HTTP.replace("login 200", "login 500"))
        result = self.verify(*self.ALL, success=False)
        self.assertIn("Odoo /web/login : HTTP 500", result.stderr)
        self.assertIn("component=verify:odoo\tresult=failed", self.journal())
        self.assertIn("component=verify:couchdb\tresult=ok", self.journal())
        self.assertIn("1 composant(s) en échec", result.stderr)

    def test_missing_or_unhealthy_container_fails(self):
        self.env["FAKE_RUNNING"] = self.RUNNING.replace("odoo-vps-wp-blog-wordpress-1 Up 3 minutes (healthy)", "")
        result = self.verify("wordpress:blog", success=False)
        self.assertIn("WordPress blog : aucun conteneur en marche", result.stderr)
        self.env["FAKE_RUNNING"] = self.RUNNING.replace("Up 2 minutes (healthy)", "Up 2 minutes (unhealthy)")
        result = self.verify("couchdb", success=False)
        self.assertIn("CouchDB : conteneur en mauvaise santé", result.stderr)

    def test_no_http_request_is_made_for_a_component_without_running_containers(self):
        self.env["FAKE_RUNNING"] = ""
        result = self.verify("odoo", "couchdb", success=False)
        self.assertIn("Odoo : aucun conteneur en marche", result.stderr)
        self.assertIn("2 composant(s) en échec", result.stderr)
        self.assertNotIn("run --rm", self.calls())

    def test_couchdb_accepts_200_and_401_but_not_a_server_error(self):
        (self.fake / "http").write_text(self.HTTP.replace("_up 401", "_up 200"))
        self.verify("couchdb")
        (self.fake / "http").write_text(self.HTTP.replace("_up 401", "_up 500"))
        result = self.verify("couchdb", success=False)
        self.assertIn("CouchDB /_up : HTTP 500", result.stderr)

    def test_only_is_mandatory_and_unknown_component_refused(self):
        self.assertIn("--only obligatoire avec verify", self.verify(success=False).stderr)
        self.assertIn("composant inconnu", self.verify("nimporte", success=False).stderr)

    def test_verify_changes_nothing_but_the_journal(self):
        before = sorted(str(p.relative_to(self.root)) for p in self.root.rglob("*") if p.is_file())
        self.verify(*self.ALL)
        after = sorted(str(p.relative_to(self.root)) for p in self.root.rglob("*") if p.is_file())
        self.assertEqual(after, sorted(before + ["backups/restore-runs.log"]))

    CADDYFILE = ("{\n\temail ops@example.org\n}\n\nexemple.be, www.exemple.be {\n\treverse_proxy odoo-app:8069\n}\n\n"
                 "couch.exemple.be {\n\treverse_proxy couchdb-app:5984\n}\n\n"
                 ":80 {\n\treverse_proxy odoo-app:8069\n}\n\nimport /etc/caddy/sites/*.caddy\n")
    HTTPS = ("https://exemple.be/web/login 200\nhttps://www.exemple.be/web/login 200\n"
             "https://couch.exemple.be/_up 401\nhttp://blog.exemple.be/wp-login.php 200\n"
             "http://172.20.0.2:80/web/login 200\n")

    def with_caddy(self, caddyfile=None, https=None):
        (self.root / "caddy/sites").mkdir(parents=True, exist_ok=True)
        (self.root / "caddy/Caddyfile").write_text(self.CADDYFILE if caddyfile is None else caddyfile)
        (self.root / "caddy/sites/blog.caddy").write_text("http://blog.exemple.be {\n\treverse_proxy wp-blog:80\n}\n")
        (self.fake / "http").write_text(self.HTTP + (self.HTTPS if https is None else https))
        self.env["FAKE_RUNNING"] = self.RUNNING + "\nodoo-vps-caddy-caddy-1 Up 1 minute"

    def test_caddy_probes_every_site_with_the_scheme_and_path_of_its_address(self):
        self.with_caddy()
        result = self.verify("caddy")
        self.assertIn("component=verify:caddy\tresult=ok", self.journal())
        calls = self.calls()
        # Adresse du conteneur Caddy sur le réseau proxy ; le nom de site est conservé (SNI, Host).
        self.assertIn("inspect", calls)
        for domain, url in [("exemple.be", "https://exemple.be/web/login"),
                            ("www.exemple.be", "https://www.exemple.be/web/login"),
                            ("couch.exemple.be", "https://couch.exemple.be/_up"),
                            ("blog.exemple.be", "http://blog.exemple.be/wp-login.php")]:
            self.assertIn(f"--add-host {domain}:172.20.0.2", calls)
            self.assertIn(url, calls)
        # Bloc « :80 » sans nom : requête HTTP vers l'adresse de Caddy, sans nom de site.
        self.assertIn("http://172.20.0.2:80/web/login", calls)
        self.assertNotIn("--add-host -:", calls)
        self.assertNotIn("--no-check-certificate", calls)
        self.assertIn("--network odoo-vps-proxy", calls)
        self.assertNotIn("pull ", calls.replace("--pull never", ""))
        self.assertIn("certificat", result.stderr)
        self.assertIn("DNS", result.stderr)

    def test_caddy_not_running_fails_without_any_request(self):
        self.with_caddy()
        self.env["FAKE_RUNNING"] = self.RUNNING
        result = self.verify("caddy", success=False)
        self.assertIn("Caddy : aucun conteneur en marche", result.stderr)
        self.assertNotIn("run --rm", self.calls())
        self.assertIn("component=verify:caddy\tresult=failed", self.journal())

    def test_a_bad_gateway_on_one_domain_fails_but_the_other_domains_are_still_probed(self):
        self.with_caddy(https=self.HTTPS.replace("blog.exemple.be/wp-login.php 200", "blog.exemple.be/wp-login.php 502"))
        result = self.verify("caddy", success=False)
        self.assertIn("http://blog.exemple.be/wp-login.php : HTTP 502", result.stderr)
        self.assertIn("Caddy https://exemple.be/web/login : HTTP 200", result.stderr)
        self.assertIn("component=verify:caddy\tresult=failed", self.journal())

    def test_a_domain_without_known_upstream_only_needs_a_non_error_answer(self):
        extra = self.CADDYFILE + "\nautre.exemple.be {\n\trespond \"ok\"\n}\n"
        self.with_caddy(caddyfile=extra)
        self.verify("caddy")
        self.assertIn("https://autre.exemple.be/", self.calls())
        self.with_caddy(caddyfile=extra, https=self.HTTPS + "https://autre.exemple.be/ 503\n")
        result = self.verify("caddy", success=False)
        self.assertIn("https://autre.exemple.be/ : HTTP 503", result.stderr)

    def test_caddy_without_any_probeable_domain_fails(self):
        self.with_caddy(caddyfile="*.exemple.be {\n\trespond \"ok\"\n}\n")
        (self.root / "caddy/sites/blog.caddy").unlink()
        result = self.verify("caddy", success=False)
        self.assertIn("aucun site", result.stderr)

    def test_explicit_ports_are_kept_and_https_is_the_default_scheme_only_for_named_sites(self):
        self.with_caddy(caddyfile="exemple.be:8443 {\n\treverse_proxy odoo-app:8069\n}\nhttps://tls.exemple.be {\n}\n"
                                  "http://web.exemple.be:8080 {\n\treverse_proxy odoo-app:8069\n}\n:443 {\n}\n",
                        https="https://exemple.be:8443/web/login 200\nhttps://tls.exemple.be/ 200\n"
                              "http://web.exemple.be:8080/web/login 200\nhttps://172.20.0.2:443/ 200\n")
        (self.root / "caddy/sites/blog.caddy").unlink()
        self.verify("caddy")
        calls = self.calls()
        for url in ["https://exemple.be:8443/web/login", "https://tls.exemple.be/",
                    "http://web.exemple.be:8080/web/login", "https://172.20.0.2:443/"]:
            self.assertIn(url, calls)

    def test_caddy_can_be_verified_with_the_other_components(self):
        self.with_caddy()
        result = self.verify("odoo", "caddy")
        self.assertIn("component=verify:odoo\tresult=ok", self.journal())
        self.assertIn("component=verify:caddy\tresult=ok", self.journal())
        self.assertIn("tout est conforme", result.stderr)

    def test_certificate_options_stay_start_only(self):
        self.with_caddy()
        result = self.run_script("platform-restore.sh", "verify", self.set_id, "--only", "caddy", "--local-tls", success=False)
        self.assertIn("ne s'utilise qu'avec start", result.stderr)


if __name__ == "__main__":
    unittest.main(verbosity=2)
