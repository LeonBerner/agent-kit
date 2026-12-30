# shellcheck shell=bash
# The scaffold script of a case sources this file. It works in the present folder, which is the empty folder of the run.

quality="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Copies the shop into a new repo, with one commit on main.
start_shop() {
  cp -R "$quality/shop/." .
  git init --quiet --initial-branch=main
  # The review skill asks before it runs code of a stranger, so the commits and the run have the same author.
  git config user.name "Shop"
  git config user.email "shop@example.com"
  git add --all
  git commit --quiet --message "feat: sell orders and list invoices"
}
