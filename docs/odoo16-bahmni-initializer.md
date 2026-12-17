# Install and verify `bahmni_initializer` on Odoo 16

This runbook documents the Docker Compose procedure used in Bahmni Standard to install or upgrade the Odoo 16 `bahmni_initializer` addon and verify that its seed data was loaded.

## Environment

The procedure was verified in the Bahmni Standard deployment with:

- Odoo version: 16
- Compose services: `odoo` and `odoodb`
- Odoo configuration: `/etc/odoo/odoo.conf`
- Database: `odoo`
- Bahmni addons directory: `/opt/bahmni-erp/bahmni-addons`
- Addons path includes: `/mnt/extra-addons,/opt/bahmni-erp/bahmni-addons,/opt/bahmni-erp/bahmni-addons/community_modules`

The `bahmni_initializer` manifest depends on:

- `base`
- `bahmni_address_mapping`
- `product`
- `bahmni_product`
- `bahmni_api_feed`

It loads these seed files:

- `data/address.seed.csv`
- `data/uom_seed.xml`
- `data/sale_shop.xml`
- `data/order_type.xml`

## 1. Check addon availability and dependencies

Confirm the addon is present in the Odoo addons path and that its manifest is installable. In the Odoo database, check module states:

```bash
docker compose exec -T odoodb sh -lc '
psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -P pager=off -c "
SELECT name, state
FROM ir_module_module
WHERE name IN (
  '''bahmni_initializer''',
  '''bahmni_address_mapping''',
  '''bahmni_api_feed''',
  '''bahmni_product'''
)
ORDER BY name;
"
'
```

Install or upgrade the dependencies first if they are not already installed. The initializer should not be run until all its dependencies are installed.

## 2. Stop the running Odoo service

```bash
docker compose stop odoo
```

## 3. Install or upgrade the initializer

Run Odoo as a one-off Compose container so it uses the Compose database network and configuration. Do not run the Odoo CLI directly with `docker compose exec odoo`: that can make Odoo try a local PostgreSQL socket instead of the `odoodb` service.

If `bahmni_initializer` is not installed yet, use `-i`:

```bash
docker compose run --rm --no-deps odoo \
  odoo -c /etc/odoo/odoo.conf -d odoo \
  -i bahmni_initializer --stop-after-init --no-http --log-level=info
```

If it is already installed and you are applying updated addon code or reloading its data, use `-u` instead:

```bash
docker compose run --rm --no-deps odoo \
  odoo -c /etc/odoo/odoo.conf -d odoo \
  -u bahmni_initializer --stop-after-init --no-http --log-level=info
```

Wait for the command to finish successfully before starting the normal Odoo service again.

## 4. Start Odoo

```bash
docker compose up -d odoo
```

Check the service logs if startup or module loading fails:

```bash
docker compose logs --tail=200 odoo
```

## 5. Verify module installation and dependencies

```bash
docker compose exec -T odoodb sh -lc '
psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -P pager=off -c "
SELECT name, state
FROM ir_module_module
WHERE name IN (
  '''bahmni_initializer''',
  '''bahmni_address_mapping''',
  '''bahmni_api_feed''',
  '''bahmni_product'''
)
ORDER BY name;
"
'
```

All four modules should report `installed`.

## 6. Verify address seed processing

Check how many address seed rows were loaded, processed, and marked with an error:

```bash
docker compose exec -T odoodb sh -lc '
psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -P pager=off -c "
SELECT
  COUNT(*) AS address_seeds,
  COUNT(*) FILTER (WHERE is_initialized) AS processed,
  COUNT(*) FILTER (WHERE init_error_message IS NOT NULL) AS errors
FROM address_seed;
"
'
```

Inspect any recorded errors:

```bash
docker compose exec -T odoodb sh -lc '
psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -P pager=off -c "
SELECT id, city_village, district, state, country, init_error_message
FROM address_seed
WHERE init_error_message IS NOT NULL
ORDER BY id;
"
'
```

The error query should return no rows. Also compare the address hierarchy totals:

```bash
docker compose exec -T odoodb sh -lc '
psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -P pager=off -c "
SELECT
  (SELECT COUNT(*) FROM address_seed) AS address_seeds,
  (SELECT COUNT(*) FROM village_village) AS villages,
  (SELECT COUNT(*) FROM state_district) AS districts,
  (SELECT COUNT(*) FROM district_subdistrict) AS subdistricts;
"
'
```

The verified deployment returned 50 address seeds, 50 villages, 6 districts, and 8 subdistricts, with all 50 seed rows processed and zero recorded errors. Counts are a useful sanity check; they do not, by themselves, prove every village is linked to the correct district or subdistrict.

## 7. Verify the other initializer seed records

The following query checks the XML-loaded records registered by the module:

```bash
docker compose exec -T odoodb sh -lc '
psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -P pager=off -c "
SELECT model, COUNT(*) AS records
FROM ir_model_data
WHERE module = '''bahmni_initializer'''
GROUP BY model
ORDER BY model;
"
'
```

In the verified deployment, the module registered:

| Model | Records |
|---|---:|
| `ir.model` | 1 |
| `ir.model.access` | 1 |
| `ir.model.fields` | 14 |
| `order.type` | 3 |
| `order.type.shop.map` | 3 |
| `sale.shop` | 1 |
| `syncable.units.mapping` | 4 |
| `uom.category` | 1 |
| `uom.uom` | 4 |

## Successful verification reference

The verified run completed with:

- `bahmni_initializer` and all four dependencies installed.
- 50 address seed records.
- 50 processed seed records.
- 0 recorded address seed errors.
- 50 villages, 6 districts, and 8 subdistricts.
- XML seed records present for order types, shop mappings, sale shop, units, and UOMs.

## Troubleshooting notes

- If the Odoo CLI reports that it cannot connect to PostgreSQL through `/var/run/postgresql/.s.PGSQL.5432`, stop and use the one-off `docker compose run --rm --no-deps odoo ...` command above. Running the CLI with `exec` may not inherit the database host/network behavior expected by the Compose deployment.
- If a dependency is not installed, install/upgrade that dependency before running the initializer.
- If `init_error_message` contains rows, inspect those rows and the Odoo logs before considering initialization successful.
- The Compose warning that the top-level `version` attribute is obsolete is informational; it does not prevent the commands from running.
