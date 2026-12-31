# Bahmni V1 to Odoo order-sync diagnostics

The script in this directory collects a read-only diagnostic snapshot for the
Bahmni V1 / Odoo 16 integration. It is intended for the production Compose
project in this directory.

## Run diagnostics

From the deployment host:

```bash
cd /home/eron/CLINICEMR/bahmni-docker/bahmni-standard
bash scripts/diagnose-odoo-order-sync.sh
```

By default it checks:

- Compose service state, health, restart counts, and image names for
  `odoo-connect`, `odoo`, `odoodb`, `openmrs`, and `openmrsdb`.
- Connector property names and presence (never values) of required
  OpenMRS/Odoo environment variables.
- Connector HTTP listener at `127.0.0.1:8053/bahmni-erp-connect/`.
- Odoo `/web/login` reachability and, when `jshell` is available, JSON-RPC
  authentication using the configured Odoo AtomFeed account.
- Odoo PostgreSQL readiness, failed-event counts by feed, and required Bahmni
  Odoo module installation states.
- OpenMRS encounter totals/latest creation date and recent encounter identifiers.
- The OpenMRS `encounter/recent` AtomFeed and event-table schemas.
- Recent connector worker, Liquibase, Tomcat, Odoo, and database error logs.

The report is written to `bahmni-standard/diagnostics/` with restrictive file
permissions. It contains operational metadata and event identifiers; review it
before sharing outside the implementation team.

Set `LOG_SINCE` to change the log window, for example:

```bash
LOG_SINCE=2h bash scripts/diagnose-odoo-order-sync.sh
```

## Guarded connector restart

If diagnostics indicate that dependencies are healthy and a connector restart
is appropriate, run:

```bash
bash scripts/diagnose-odoo-order-sync.sh --restart-connector
```

The script requires Odoo HTTP and PostgreSQL readiness checks to pass, then
requires the operator to type `RESTART-ODOO-CONNECT`. It restarts only the
`odoo-connect` service and verifies the connector HTTP listener afterward.

## Important safety boundaries

The script does **not**:

- reset or advance AtomFeed markers;
- replay, delete, or modify failed events;
- run Odoo module upgrades or database migrations;
- restart OpenMRS, Odoo, or database containers;
- delete Docker volumes, prune Docker resources, or change application data.

A connector restart cannot fix missing OpenMRS AtomFeed publication, invalid
credentials, an unavailable database, or failed events that require a
root-cause correction. Use the collected report to identify the failing layer
before making a targeted change. Do not bulk-replay failed events.
