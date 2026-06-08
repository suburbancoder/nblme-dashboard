#!/usr/bin/env bash
set -euo pipefail

# test_view.sh - Runs the analytics verification query standalone

# Load variables from .env file if available
ENV_FILE="$(dirname "$0")/.env"
if [[ -f "$ENV_FILE" ]]; then
  echo "Loading environment from $ENV_FILE..."
  # shellcheck disable=SC1090
  source "$ENV_FILE"
fi

# Ensure PROJECT_ID is provided
if [[ -z "${PROJECT_ID:-}" ]]; then
  echo "Error: PROJECT_ID is not set."
  echo "Please set the PROJECT_ID environment variable or create a .env file."
  exit 1
fi

# Ensure required variables are provided
for var in BQ_LOCATION BQ_DATASET BQ_VIEW; do
  if [[ -z "${!var:-}" ]]; then
    echo "Error: $var is not set. Please check your .env file."
    exit 1
  fi
done

echo "=== Testing NotebookLM usage analytical view in BigQuery ==="
echo "=== View: $PROJECT_ID:$BQ_DATASET.$BQ_VIEW ==="
echo ""

bq query --project_id="$PROJECT_ID" \
--location="$BQ_LOCATION" \
--use_legacy_sql=false \
"SELECT * FROM \`$PROJECT_ID.$BQ_DATASET.$BQ_VIEW\` ORDER BY timestamp DESC LIMIT 3" || echo "Notice: Sample query execution failed. Verify that logs have been routed to the view first."

echo ""
echo "Or view it directly in BigQuery Studio: https://console.cloud.google.com/bigquery?project=$PROJECT_ID&ws=!1m5!1m4!4m3!1s$PROJECT_ID!2s$BQ_DATASET!3s$BQ_VIEW"