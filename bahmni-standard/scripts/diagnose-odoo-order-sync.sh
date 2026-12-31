#!/usr/bin/env bash
#
# Bahmni V1 -> Odoo order-sync diagnostics and guarded connector recovery.
#
# Run from any directory:
#   bash /path/to/bahmni-standard/scripts/diagnose-odoo-order-sync.sh
#
# Diagnostic-only (default):
#   bash scripts/diagnose-odoo-order-sync.sh
#
# Restart ONLY odoo-connect after dependency preflight + confirmation:
#   bash scripts/diagnose-odoo-order-sync.sh --restart-connector
#
# This script never resets AtomFeed markers, replays failed events, deletes data,
# prunes Docker, restarts databases, or restarts unrelated services.

set -Eeuo pipefail
umask 077

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
BAHMNI_DIR="$(cd -- "${SCRIPT_DIR}/.." && pwd)"
cd "$BAHMNI_DIR"

MODE="${1:---diagnose}"
case "$MODE" in
  --diagnose|--restart-connector|--help|-h) ;;
  *) echo "Unknown option: $MODE" >&2; exit 2 ;;
esac

if [[ "$MODE" == "--help" || "$MODE" == "-h" ]]; then
  sed -n '1,28p' "$0"
  exit 0
fi

if [[ ! -f docker-compose.yml && ! -f compose.yml && ! -f compose.yaml ]]; then
  echo "ERROR: Run this from the bahmni-standard deployment directory." >&2
  exit 2
fi
command -v docker >/dev/null || { echo "ERROR: docker is required." >&2; exit 2; }
docker compose version >/dev/null 2>&1 || { echo "ERROR: Docker Compose v2 is required." >&2; exit 2; }

LOG_SINCE="${LOG_SINCE:-24h}"
REPORT_DIR="${REPORT_DIR:-./diagnostics}"
mkdir -p "$REPORT_DIR"
REPORT_FILE="$REPORT_DIR/odoo-order-sync-$(date +%Y%m%d-%H%M%S).log"
exec > >(tee -a "$REPORT_FILE") 2>&1

section() { printf '\n\n========== %s ==========\n' "$1"; }
note() { printf '[INFO] %s\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*"; }
ok() { printf '[OK] %s\n' "$*"; }
fail() { printf '[FAIL] %s\n' "$*"; }

service_exists() {
  docker compose config --services 2>/dev/null | grep -qx "$1"
}

compose_exec() {
  local service="$1"; shift
  docker compose exec -T "$service" "$@"
}

http_code_in_connector() {
  local url="$1"
  compose_exec odoo-connect sh -lc 'curl --silent --show-error --output /dev/null --write-out "%{http_code}" --max-time 12 "$1"' sh "$url" 2>&1
}

section "RUN CONTEXT"
printf 'Timestamp: %s\n' "$(date -Is)"
printf 'Host: %s\n' "$(hostname)"
printf 'Deployment directory: %s\n' "$BAHMNI_DIR"
printf 'Compose project: %s\n' "$(docker compose ls --format json 2>/dev/null | grep -o '"Name":"[^"]*"' | head -n1 | cut -d'"' -f4 || true)"
printf 'Log window: %s\n' "$LOG_SINCE"
printf 'Mode: %s\n' "$MODE"
printf 'Report: %s\n' "$REPORT_FILE"
note "Passwords and full environment values are intentionally excluded from this report."

section "COMPOSE SERVICE STATUS"
docker compose ps -a || true

section "CONTAINER HEALTH AND RESTART COUNTS"
for svc in odoo-connect odoo odoodb openmrs openmrsdb; do
  if service_exists "$svc"; then
    cid="$(docker compose ps -q "$svc" 2>/dev/null | head -n1)"
    if [[ -n "$cid" ]]; then
      docker inspect --format 'service='"$svc"' status={{.State.Status}} health={{if .State.Health}}{{.State.Health.Status}}{{else}}not-configured{{end}} restart_count={{.RestartCount}} image={{.Config.Image}}' "$cid" 2>/dev/null || true
    else
      warn "$svc has no running container."
    fi
  fi
done

section "CONNECTOR CONFIGURATION KEYS AND SECRET PRESENCE"
if service_exists odoo-connect && docker compose ps -q odoo-connect | grep -q .; then
  compose_exec odoo-connect sh -lc '
    CFG=/opt/bahmni-erp-connect/etc/erp-atomfeed.properties.template
    if [ -r "$CFG" ]; then
      echo "Relevant property names (values suppressed):"
      grep -niE "^(openmrs|openerp)\.(user|password|host|port|database)=" "$CFG" | sed "s/=.*$/=<value-suppressed>/"
    else
      echo "Connector properties template not found at expected path."
    fi
    echo
    echo "Required environment variables (presence only):"
    for v in OPENMRS_HOST OPENMRS_PORT OPENMRS_ATOMFEED_USER OPENMRS_ATOMFEED_PASSWORD ODOO_HOST ODOO_PORT ODOO_ATOMFEED_USER ODOO_ATOMFEED_PASSWORD ODOO_DB_SERVER ODOO_DB_USERNAME ODOO_DB_PASSWORD; do
      eval "value=\\$v"
      if [ -n "$value" ]; then printf "%s=SET\n" "$v"; else printf "%s=MISSING\n" "$v"; fi
    done
    echo
    echo "Connector environment variable names:"
    env | cut -d= -f1 | grep -Ei "OPENMRS|ODOO" | sort
  ' || warn "Could not inspect connector configuration."
else
  warn "odoo-connect is not running; container-side configuration checks skipped."
fi

section "CONNECTOR HTTP LISTENER (PORT 8053)"
if service_exists odoo-connect && docker compose ps -q odoo-connect | grep -q .; then
  code="$(http_code_in_connector 'http://127.0.0.1:8053/bahmni-erp-connect/' || true)"
  printf 'GET /bahmni-erp-connect/ -> HTTP %s\n' "$code"
  [[ "$code" == "200" ]] && ok "Connector HTTP listener responds." || fail "Connector listener did not return HTTP 200 (a blank result can mean curl/network failure)."
else
  warn "Skipped: odoo-connect is not running."
fi

section "ODOO WEB ENDPOINT FROM CONNECTOR"
ODOO_WEB_CODE=""
if service_exists odoo-connect && docker compose ps -q odoo-connect | grep -q .; then
  ODOO_WEB_CODE="$(compose_exec odoo-connect sh -lc 'curl --silent --show-error --output /dev/null --write-out "%{http_code}" --max-time 12 "http://$ODOO_HOST:$ODOO_PORT/web/login"' 2>&1 || true)"
  printf 'GET ODOO_HOST:ODOO_PORT/web/login -> HTTP %s\n' "$ODOO_WEB_CODE"
  [[ "$ODOO_WEB_CODE" == "200" ]] && ok "Odoo login page is reachable from connector." || fail "Odoo login endpoint is not returning HTTP 200."
else
  warn "Skipped: connector is not running."
fi

section "ODOO ATOMFEED USER AUTHENTICATION (JSON-RPC)"
if service_exists odoo-connect && docker compose ps -q odoo-connect | grep -q .; then
  compose_exec odoo-connect sh -lc '
    if ! command -v jshell >/dev/null 2>&1; then
      echo "SKIPPED: jshell is unavailable; HTTP reachability was checked separately."
      exit 0
    fi
    cat > /tmp/odoo-auth-check.jsh <<'"'"'JSH'"'"'
import java.net.URI;
import java.net.http.*;
import java.nio.charset.StandardCharsets;
String host = System.getenv("ODOO_HOST");
String port = System.getenv("ODOO_PORT");
String user = System.getenv("ODOO_ATOMFEED_USER");
String pass = System.getenv("ODOO_ATOMFEED_PASSWORD");
String db = System.getenv().getOrDefault("ODOO_DATABASE", "odoo");
String quote(String s) { return "\"" + s.replace("\\", "\\\\").replace("\"", "\\\"").replace("\n", "\\n").replace("\r", "\\r") + "\""; }
if (host == null || port == null || user == null || pass == null || user.isEmpty() || pass.isEmpty()) {
  System.out.println("Odoo JSON-RPC authentication: SKIPPED (required variables missing)");
} else {
  String body = "{\"jsonrpc\":\"2.0\",\"method\":\"call\",\"params\":{\"service\":\"common\",\"method\":\"authenticate\",\"args\":[" + quote(db) + "," + quote(user) + "," + quote(pass) + ",{}]},\"id\":1}";
  var request = HttpRequest.newBuilder(URI.create("http://" + host + ":" + port + "/jsonrpc"))
    .header("Content-Type", "application/json")
    .POST(HttpRequest.BodyPublishers.ofString(body, StandardCharsets.UTF_8)).build();
  var response = HttpClient.newHttpClient().send(request, HttpResponse.BodyHandlers.ofString());
  String payload = response.body();
  boolean authenticated = payload.matches("(?s).*\\\"result\\\"\\s*:\\s*[1-9][0-9]*.*") && !payload.contains("\"error\"");
  System.out.println("HTTP status: " + response.statusCode());
  System.out.println("Odoo authentication: " + (authenticated ? "SUCCESS" : "FAILED"));
  System.out.println("Response body and credentials suppressed.");
}
/exit
JSH
    jshell --execution local /tmp/odoo-auth-check.jsh 2>&1 | grep -E "HTTP status:|Odoo authentication:|SKIPPED|Exception|Error" | tail -n 12
    rm -f /tmp/odoo-auth-check.jsh
  ' || warn "JSON-RPC authentication test could not complete."
else
  warn "Skipped: connector is not running."
fi

section "ODOO DATABASE READINESS"
if service_exists odoodb && docker compose ps -q odoodb | grep -q .; then
  compose_exec odoodb sh -lc 'pg_isready -h 127.0.0.1 -U "${POSTGRES_USER:-odoo}" -d "${POSTGRES_DB:-odoo}"' || fail "Odoo PostgreSQL readiness check failed."
else
  fail "odoodb is not running."
fi

section "ODOO FAILED EVENTS AND REQUIRED MODULES"
if service_exists odoodb && docker compose ps -q odoodb | grep -q .; then
  if compose_exec odoodb sh -lc 'psql -X -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Atqc "SELECT to_regclass($$public.failed_events$$)"' 2>/dev/null | grep -q failed_events; then
    compose_exec odoodb sh -lc 'psql -X -U "$POSTGRES_USER" -d "$POSTGRES_DB" -v ON_ERROR_STOP=1 -P pager=off -c "SELECT feed_uri, COUNT(*) AS failed_count, MAX(failed_at) AS latest_failure, MAX(retries) AS max_retries FROM failed_events GROUP BY feed_uri ORDER BY latest_failure DESC;"' || warn "Could not query failed_events."
  else
    warn "public.failed_events table not found in Odoo database."
  fi
  compose_exec odoodb sh -lc 'psql -X -U "$POSTGRES_USER" -d "$POSTGRES_DB" -v ON_ERROR_STOP=1 -P pager=off -c "SELECT name, state, latest_version FROM ir_module_module WHERE name IN ($$bahmni_sale$$,$$bahmni_api_feed$$,$$bahmni_product$$,$$bahmni_initializer$$) ORDER BY name;"' || warn "Could not query Odoo module status."
else
  warn "Skipped: odoodb is not running."
fi

section "OPENMRS DATABASE ENCOUNTER SUMMARY"
if service_exists openmrsdb && docker compose ps -q openmrsdb | grep -q .; then
  compose_exec openmrsdb sh -lc '
    mysql --batch --raw -u"$MYSQL_USER" -p"$MYSQL_PASSWORD" "$MYSQL_DATABASE" -e "
      SELECT COUNT(*) AS nonvoided_encounters, MAX(date_created) AS latest_encounter_created
      FROM encounter WHERE voided=0;
      SELECT encounter_id, date_created, uuid, voided
      FROM encounter WHERE voided=0 ORDER BY date_created DESC LIMIT 10;
    "
  ' || warn "OpenMRS encounter query failed."
else
  warn "openmrsdb is not running."
fi

section "OPENMRS ATOMFEED ENCOUNTER/RECENT"
if service_exists odoo-connect && docker compose ps -q odoo-connect | grep -q .; then
  compose_exec odoo-connect sh -lc '
    FEED="http://$OPENMRS_HOST:$OPENMRS_PORT/openmrs/ws/atomfeed/encounter/recent"
    TMP=/tmp/odoo-sync-encounter-feed.xml
    if curl --silent --show-error --fail --compressed --max-time 20 \
      --user "$OPENMRS_ATOMFEED_USER:$OPENMRS_ATOMFEED_PASSWORD" "$FEED" -o "$TMP"; then
      echo "Feed request: SUCCESS"
      echo "Entry count: $(grep -o "<entry" "$TMP" | wc -l | tr -d " ")"
      echo "Feed IDs:"
      grep -oE "<id>[^<]+" "$TMP" | tail -n 10 || true
      echo "Feed links:"
      grep -oE "<link[^>]*href=\"[^\"]+" "$TMP" | tail -n 10 || true
      rm -f "$TMP"
    else
      echo "Feed request: FAILED"
      rm -f "$TMP"
      exit 1
    fi
  ' || warn "Could not fetch OpenMRS encounter AtomFeed."
else
  warn "Skipped: connector is not running."
fi

section "OPENMRS ATOMFEED EVENT TABLES"
if service_exists openmrsdb && docker compose ps -q openmrsdb | grep -q .; then
  compose_exec openmrsdb sh -lc '
    mysql --batch --raw -u"$MYSQL_USER" -p"$MYSQL_PASSWORD" "$MYSQL_DATABASE" -e "
      SHOW TABLES LIKE "%event%";
      DESCRIBE event_records;
      DESCRIBE event_records_queue;
      DESCRIBE event_records_offset_marker;
    "
  ' || warn "Could not inspect one or more OpenMRS event table schemas."
fi

section "RECENT CONNECTOR WORKER AND ERROR LOGS"
if service_exists odoo-connect; then
  docker compose logs --no-color --since "$LOG_SINCE" odoo-connect 2>&1 |
    grep -Ei 'OpenERPSaleOrderEventWorker|OpenERPLabTestServiceEventWorker|encounter/recent|bahmni-saleorder|Processing event|successfully processed|failed to process|failed event|liquibase|database system is in recovery|connection refused|session is null|no session cookie|ERROR|Exception|Started|Tomcat|8053' |
    tail -n 180 || true
else
  warn "No odoo-connect service in this Compose project."
fi

section "ODOO AND DATABASE ERROR LOGS"
for svc in odoo odoodb openmrs openmrsdb; do
  if service_exists "$svc"; then
    echo "--- $svc ---"
    docker compose logs --no-color --since "$LOG_SINCE" "$svc" 2>&1 |
      grep -Ei 'ERROR|FATAL|Exception|recovery mode|connection refused|database system is starting|database system is ready|Traceback|failed' |
      tail -n 45 || true
  fi
done

section "INTERPRETATION GUIDE"
cat <<'GUIDE'
1. odoodb not healthy / pg_isready fails / logs say "database system is in recovery mode":
   resolve PostgreSQL readiness first. Do not repeatedly restart the connector.
2. Connector process is Up but /bahmni-erp-connect/ is not HTTP 200:
   inspect startup logs and confirm the embedded Tomcat HTTP connector is initialized.
3. Odoo /web/login is not HTTP 200:
   investigate ODOO_HOST/ODOO_PORT, Odoo service health, and Docker network connectivity.
4. Odoo JSON-RPC authentication fails:
   verify the configured ODOO_ATOMFEED_USER/password and that the user is active with required access.
   Never paste credentials into a ticket or diagnostic report.
5. OpenMRS encounter table has newer rows but encounter/recent has no newer feed entry:
   investigate OpenMRS AtomFeed event publishing and event_records/event_records_queue;
   do not move the connector marker to compensate.
6. Feed has entries newer than the marker but workers do not process them:
   investigate connector worker logs, marker state, and failed-event handling.
7. failed_events has rows or retries reached their limit:
   inspect the root error and event age first. Do not bulk replay or delete failed events.
8. Required Odoo modules should be installed: bahmni_sale, bahmni_api_feed,
   bahmni_product, bahmni_initializer.
GUIDE

if [[ "$MODE" == "--restart-connector" ]]; then
  section "GUARDED CONNECTOR RESTART"
  if ! service_exists odoo-connect || ! docker compose ps -q odoo-connect | grep -q .; then
    fail "odoo-connect service/container is unavailable; no restart attempted."
    exit 1
  fi
  if [[ "$ODOO_WEB_CODE" != "200" ]]; then
    fail "Odoo login endpoint preflight did not pass; refusing connector restart."
    exit 1
  fi
  if ! compose_exec odoodb sh -lc 'pg_isready -h 127.0.0.1 -U "$POSTGRES_USER" -d "$POSTGRES_DB"' >/dev/null 2>&1; then
    fail "Odoo PostgreSQL preflight did not pass; refusing connector restart."
    exit 1
  fi
  echo "This action restarts ONLY the odoo-connect service."
  echo "It does NOT replay events, reset markers, or restart any database."
  if [[ ! -t 0 ]]; then
    fail "Interactive confirmation required; no restart attempted."
    exit 1
  fi
  read -r -p "Type RESTART-ODOO-CONNECT to proceed: " answer
  if [[ "$answer" != "RESTART-ODOO-CONNECT" ]]; then
    note "Confirmation not received. No changes made."
    exit 0
  fi
  docker compose restart odoo-connect
  sleep 8
  docker compose ps odoo-connect
  code="$(http_code_in_connector 'http://127.0.0.1:8053/bahmni-erp-connect/' || true)"
  printf 'Post-restart connector HTTP status: %s\n' "$code"
  [[ "$code" == "200" ]] && ok "Connector listener is responding after restart." || fail "Connector listener still not healthy; inspect this report and connector logs."
  docker compose logs --no-color --since 3m odoo-connect 2>&1 |
    grep -Ei 'ERROR|Exception|liquibase|recovery mode|OpenERPSaleOrderEventWorker|encounter/recent|8053|Started' |
    tail -n 100 || true
fi

section "COMPLETED"
printf 'Diagnostic report saved to: %s\n' "$REPORT_FILE"
note "Share the report after reviewing it for any locally sensitive operational details."
note "No data, event markers, failed-event rows, or Docker volumes were modified by diagnostic mode."
