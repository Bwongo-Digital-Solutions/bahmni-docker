# Crater inventory integration for Bahmni-lite

Bahmni-lite uses the inventory-enabled Crater PHP image built from
[Bwongo-Digital-Solutions/crater](https://github.com/Bwongo-Digital-Solutions/crater),
with the Uganda currency/company overlay retained.

## Image

The inventory workflows are maintained on the Crater `eron-prod` branch.
The published image for this release is:

```text
ghcr.io/bwongo-digital-solutions/crater-php:1.0.0-inventory-uganda3
```

The image includes the tabbed inventory interface and the expanded stock
workflows. The GHCR package must be public, or the Bahmni-lite host must be
authenticated to pull it.

The existing Docker Hub image remains the safe Compose default. To enable this
release, set the repository and tag in the host's uncommitted `.env` file:

```dotenv
CRATER_PHP_IMAGE_REPOSITORY=ghcr.io/bwongo-digital-solutions/crater-php
CRATER_PHP_IMAGE_TAG=1.0.0-inventory-uganda3
```

Do not commit the host's real `.env` or credentials.

## Included inventory workflows

The inventory screen is divided into Dashboard, Products, Warehouses,
Procurement, Department Requests, Stock Operations, Stock Control, Reports,
and Settings tabs.

The release includes:
- Supplier records and purchase orders with approval.
- Goods Received Notes with delivered, accepted, and rejected quantities,
  supplier delivery-note and invoice references.
- Department requisitions with approval and partial fulfilment.
- Department and supplier returns.
- Internal transfers with dispatch and destination receipt confirmation;
  dispatched stock remains in transit until received.
- Physical stocktake sessions, counted quantities, variance posting, and
  adjustment history.
- Batch and expiry tracking with FEFO issue allocation.
- Reorder point, safety stock, maximum stock, lead time, and barcode fields.
- Stock valuation, department consumption, movement summaries, and a
  traceable movement ledger.

## Apply the database migration

After the image has been published and pulled, run the migration once:

```sh
docker compose --profile bahmni-lite pull crater-php
docker compose --profile bahmni-lite up -d craterdb crater-php
docker compose exec crater-php php artisan migrate --force
```

The migration adds the inventory workflow tables and stock-planning fields.
It preserves existing invoices, customers, payments, items, and stock
records. Take the normal database backup before applying migrations in a
production environment.

## Operational notes

- Stock is company-scoped.
- Batch issue allocation follows FEFO.
- Transfers are not available at the destination until receipt is confirmed.
- Patient returns are not automatically returned to saleable stock; returned
  items require inspection and an explicit stock decision.
- Use the Inventory reports and movement ledger for reconciliation and audit.
