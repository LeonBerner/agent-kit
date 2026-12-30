#!/usr/bin/env bash
# Makes the shop, with the change on the branch invoice-download.
set -euo pipefail

source "$(dirname "$0")/../start-shop.sh"
start_shop
git switch --quiet --create invoice-download
git apply "$quality/review-invoice-download/change.patch"
git add --all
git commit --quiet --message "feat: download an invoice as text"
