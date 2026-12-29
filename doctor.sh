#!/usr/bin/env bash
# Checks a Codeveira deployment's .env and host before `docker compose up`
# or `make upgrade`, and says what's wrong: `make doctor`. Changes nothing.
set -u
cd "$(dirname "$0")" || exit 1

fails=0
warns=0
ok()   { printf '  ok    %s\n' "$1"; }
warn() { printf '  WARN  %s\n' "$1"; warns=$((warns + 1)); }
fail() { printf '  FAIL  %s\n' "$1"; fails=$((fails + 1)); }

# The value .env gives name, "" if none (the last line wins, like compose).
env_get() {
	[ -f .env ] || return 0
	grep -E "^[[:space:]]*$1=" .env | tail -n 1 | sed -E "s/^[[:space:]]*$1=//; s/^[\"']//; s/[\"']$//"
}

echo "Tools"
if command -v docker >/dev/null 2>&1; then ok "docker: $(docker --version | head -n 1)"; else fail "docker isn't installed"; fi
if docker compose version >/dev/null 2>&1; then ok "docker compose: $(docker compose version --short 2>/dev/null)"; else fail "docker compose (v2) isn't available"; fi
if docker info >/dev/null 2>&1; then ok "the Docker daemon answers"; else fail "the Docker daemon doesn't answer (is it running, and may this user use it?)"; fi
# json-file, Docker's default, keeps every log line unless told a size:
# the containers' logs then fill the disk in the end.
if [ "$(docker info --format '{{.LoggingDriver}}' 2>/dev/null)" = json-file ] &&
	! grep -qs '"max-size"' /etc/docker/daemon.json "${XDG_CONFIG_HOME:-$HOME/.config}/docker/daemon.json"; then
	warn "Docker keeps container logs without a size limit (json-file, no max-size): put {\"log-opts\": {\"max-size\": \"10m\", \"max-file\": \"5\"}} in /etc/docker/daemon.json and restart Docker"
fi

echo ".env"
if [ ! -f .env ]; then
	fail ".env is missing: cp .env.example .env && chmod 600 .env, then fill it in"
else
	ok ".env exists"
	# It holds the database password (and keys): other users of the host
	# needn't read it.
	case "$(stat -c %a .env 2>/dev/null)" in
	*[0-7][1-7] | *[1-7][0-7]) warn ".env can be read by other users of this host (it holds passwords and keys): chmod 600 .env" ;;
	esac
	pw="$(env_get DB_PASSWORD)"
	case "$pw" in
	"") fail "DB_PASSWORD is empty" ;;
	your_secure_password) fail "DB_PASSWORD is still the example's" ;;
	*[!A-Za-z0-9]*) warn "DB_PASSWORD has characters other than letters and digits: it goes into a URL, where / @ # : ? break it" ;;
	*) if [ ${#pw} -lt 12 ]; then warn "DB_PASSWORD is shorter than 12 characters"; else ok "DB_PASSWORD is set"; fi ;;
	esac
	pw="$(env_get ADMIN_PASSWORD)"
	case "$pw" in
	"") fail "ADMIN_PASSWORD is empty" ;;
	change-me-before-first-run) fail "ADMIN_PASSWORD is still the example's" ;;
	*) if [ ${#pw} -lt 12 ]; then warn "ADMIN_PASSWORD is shorter than 12 characters"; else ok "ADMIN_PASSWORD is set"; fi ;;
	esac
	skb="$(env_get SECRET_KEY_BASE)"
	if [ -z "$skb" ] && [ -z "$(env_get RAILS_MASTER_KEY)" ]; then
		fail "SECRET_KEY_BASE is empty (openssl rand -hex 64)"
	elif [ -n "$skb" ] && [ ${#skb} -lt 64 ]; then
		warn "SECRET_KEY_BASE is shorter than 64 characters (openssl rand -hex 64)"
	else
		ok "SECRET_KEY_BASE is set"
	fi
	p="$(env_get ACTIVE_RECORD_ENCRYPTION_PRIMARY_KEY)"
	d="$(env_get ACTIVE_RECORD_ENCRYPTION_DETERMINISTIC_KEY)"
	s="$(env_get ACTIVE_RECORD_ENCRYPTION_KEY_DERIVATION_SALT)"
	if [ -z "$p" ] || [ -z "$d" ] || [ -z "$s" ]; then
		fail "an ACTIVE_RECORD_ENCRYPTION_* key is empty: set all three (openssl rand -hex 32 each)"
	elif [ "$p" = "$d" ] || [ "$p" = "$s" ] || [ "$d" = "$s" ]; then
		fail "the three ACTIVE_RECORD_ENCRYPTION_* values must differ"
	else
		ok "the ACTIVE_RECORD_ENCRYPTION_* keys are set (keep a copy with the backups: without them encrypted columns can't be read)"
	fi
	prev="$(env_get ACTIVE_RECORD_ENCRYPTION_PREVIOUS_PRIMARY_KEY)"
	if [ -n "$prev" ] && [ "$prev" = "$p" ]; then
		fail "ACTIVE_RECORD_ENCRYPTION_PREVIOUS_PRIMARY_KEY is the current primary key: the new key goes in ACTIVE_RECORD_ENCRYPTION_PRIMARY_KEY, the old one here"
	elif [ -n "$prev" ]; then
		warn "ACTIVE_RECORD_ENCRYPTION_PREVIOUS_PRIMARY_KEY is set: a key change is under way; run make reencrypt, and once a backup made after it exists, empty it"
	fi
	host="$(env_get APP_HOST)"
	case "$host" in
	"" | https://codereview.example.com) fail "APP_HOST isn't set to your address (e.g. https://codereview.yourcompany.com)" ;;
	*/) fail "APP_HOST ends in /: leave it out" ;;
	https://*) ok "APP_HOST is $host" ;;
	http://*) warn "APP_HOST is http://: links in mails and webhooks go out unencrypted" ;;
	*) fail "APP_HOST isn't an http(s) URL" ;;
	esac
	case "$(env_get WEBAUTHN_ORIGIN)" in
	"") ;;
	https://*/?*) fail "WEBAUTHN_ORIGIN has a path: give just the origin (https://host[:port])" ;;
	https://*) ok "WEBAUTHN_ORIGIN is set" ;;
	*) fail "WEBAUTHN_ORIGIN isn't an https:// origin: browsers allow security keys and passkeys only over https" ;;
	esac
	case "$(env_get SMTP_HOST)" in
	"") warn "SMTP_HOST is empty: Codeveira sends no mail (invitations, notifications, password resets)" ;;
	smtp.example.com) warn "SMTP_HOST is still the example's: mail won't go out" ;;
	*) ok "SMTP_HOST is set" ;;
	esac
	case "$(env_get SMTP_HOST)" in
	""|localhost|127.*) ;;
	*) case "$(env_get SMTP_TLS | tr '[:upper:]_' '[:lower:]-')" in
		none) warn "SMTP_TLS=none: mail (password resets among it) and the SMTP password go to $(env_get SMTP_HOST) unencrypted" ;;
		starttls-auto) warn "SMTP_TLS=starttls-auto: mail to $(env_get SMTP_HOST) is encrypted only if offered; anyone in between can remove the offer (use starttls or ssl)" ;;
		esac ;;
	esac
	if [ "$(env_get SMTP_VERIFY_TLS | tr '[:upper:]' '[:lower:]')" = false ]; then warn "SMTP_VERIFY_TLS=false: any certificate is taken from the mail server, so anyone in between can read password-reset mails"; fi
	if [ -n "$(env_get LDAP_HOST)" ] && [ "$(env_get LDAP_SSL)" != true ] && [ "$(env_get LDAP_START_TLS)" != true ]; then warn "LDAP_HOST is set without LDAP_SSL=true or LDAP_START_TLS=true: every password signing in crosses the network readable"; fi
	if [ "$(env_get LDAP_TLS_VERIFY | tr '[:upper:]' '[:lower:]')" = false ]; then warn "LDAP_TLS_VERIFY=false: any certificate is taken from the directory, so anyone in between can read every password signing in (give LDAP_CA_CERT_PATH instead)"; fi
	if [ -z "$(env_get REDIS_PASSWORD)" ]; then warn "REDIS_PASSWORD is empty: anything on the Docker network can queue Sidekiq jobs (openssl rand -hex 32)"; else ok "REDIS_PASSWORD is set"; fi
	inbound="$(env_get INBOUND_EMAIL_DOMAIN)"
	if [ -n "$inbound" ] && [ "$inbound" != mail.example.com ] && [ -z "$(env_get MAIL_AUTHSERV_ID)" ]; then
		warn "INBOUND_EMAIL_DOMAIN is set but MAIL_AUTHSERV_ID isn't: every emailed patch is by \"Email contributor\", nobody's vouched for"
	fi
fi

echo "Compose"
if docker compose config -q >/dev/null 2>&1; then ok "docker-compose.yml and .env resolve"; else fail "docker compose config fails: run it to see why"; fi

# A running stack: is the app's database role a superuser (installs from
# before the non-superuser role)?
if [ -n "$(docker compose ps -q db 2>/dev/null)" ]; then
	echo "Database"
	super="$(docker compose exec -T db psql -U codereview -d codereview -Atc "SELECT rolsuper FROM pg_roles WHERE rolname = current_user" 2>/dev/null || true)"
	case "$super" in
	t) warn "codereview is the database's superuser: back up, stop everything but db, and run ./drop-db-superuser.sh" ;;
	f) ok "codereview isn't a database superuser" ;;
	*) warn "couldn't ask the database whether codereview is a superuser" ;;
	esac
fi

if [ -f .env ] && command -v curl >/dev/null 2>&1; then
	echo "Published image"
	tag="$(env_get IMAGE_TAG)"
	tag="${tag:-latest}"
	token="$(curl -fsS "https://ghcr.io/token?scope=repository:codeveira/codeveira:pull" 2>/dev/null | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')"
	if [ -z "$token" ]; then
		warn "ghcr.io/codeveira/codeveira isn't public: docker login ghcr.io first"
	else
		code="$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $token" \
			-H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.docker.distribution.manifest.v2+json' \
			"https://ghcr.io/v2/codeveira/codeveira/manifests/$tag")"
		if [ "$code" = 200 ]; then ok "ghcr.io/codeveira/codeveira:$tag is published"; else fail "ghcr.io/codeveira/codeveira:$tag isn't there (HTTP $code)"; fi
	fi
fi

echo
if [ "$fails" -gt 0 ]; then
	echo "$fails problem(s), $warns warning(s): fix the problems before starting."
	exit 1
fi
echo "No problems, $warns warning(s)."
