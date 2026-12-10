# Crater inventory integration for Bahmni-lite

Bahmni-lite uses the inventory-enabled Crater PHP image built from
[Bwongo-Digital-Solutions/crater](https://github.com/Bwongo-Digital-Solutions/crater).

## Image

The Crater source branch is `feature/inventory-stock-management`. Its
`Publish Crater inventory image` workflow publishes:

- `ghcr.io/bwongo-digital-solutions/crater-php:1.0.0-uganda2`
- `ghcr.io/bwongo-digital-solutions/crater-php:1.0.0-inventory-uganda2`

The image starts from the published Crater PHP base and reapplies the existing
Uganda overlay (UGX currency, company defaults, and invoice/payment currency
handling) alongside the inventory code. Make the GHCR package public, or configure
the Bahmni-lite host with permission to pull it.

The existing Docker Hub image remains the safe Compose default. To enable the
inventory image, set the repository and tag in the host's uncommitted `.env` file:

```dotenv
CRATER_PHP_IMAGE_REPOSITORY=ghcr.io/bwongo-digital-solutions/crater-php
CRATER_PHP_IMAGE_TAG=1.0.0-inventory-uganda2
```

Do not commit the host's real `.env` or credentials.

## Apply the database migration

After the image has been published and pulled, run the migration once:

```sh
docker compose --profile bahmni-lite pull crater-php
docker compose --profile bahmni-lite up -d craterdb crater-php
docker compose exec crater-php php artisan migrate --force
```

The migration adds inventory stores, stock batches, stock movement history,
item stock-tracking fields, the invoice stock-issue marker, and inventory
permissions for existing company super administrators. It does not
delete or rewrite existing Crater invoices, customers, payments, or items.
Existing items remain non-stock-tracked until explicitly enabled.

## Clinic inventory workflow

1. Enable **Track stock** and set a reorder level on the Crater item.
2. Create the clinic stores (for example, Main Store and Pharmacy).
3. Receive stock with its batch number, expiry date, quantity, and cost.
4. Use adjustments for counted variances and transfers to move stock between
   stores.
5. Issue an invoice containing tracked items. Crater deducts stock from the
   default active store using FEFO (earliest expiry first) and refuses an issue
   when unexpired stock is insufficient.
6. Review low-stock items, approaching expiries, batch balances, and movement
   history in Inventory.

The feature is company-scoped. Stock is not deducted from estimates or draft
invoices. Issued invoices create auditable stock movements; editing an issued
invoice reverses its previous stock issue and recalculates the issue within
the same database transaction. Deleting an issued invoice restores its stock
before the invoice is removed.
