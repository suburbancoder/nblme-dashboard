#!/usr/bin/env bash
set -euo pipefail

# deploy.sh - Automates NotebookLM usage dashboard observability infrastructure setup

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
for var in BQ_LOCATION NBLM_LOCATION SINK_NAME BQ_DATASET BQ_VIEW; do
  if [[ -z "${!var:-}" ]]; then
    echo "Error: $var is not set. Please check your .env file."
    exit 1
  fi
done

echo "=== Deploying Observability Pipeline for Project: $PROJECT_ID ==="
echo "=== Using BigQuery Location: $BQ_LOCATION ==="
echo "=== Using Discovery Engine Location: $NBLM_LOCATION ==="
echo "=== Using BigQuery Dataset: $BQ_DATASET ==="
echo "=== Using BigQuery View: $BQ_VIEW ==="
echo "=== Using Log Sink Name: $SINK_NAME ==="

# Step 1: Enable Data Access logs
echo "[1/7] Setting up Data Access logs for discoveryengine.googleapis.com via gcloud..."
TEMP_POLICY="$(mktemp)"
TEMP_UPDATED="$(mktemp)"

# 1. Read current IAM policy to a temporary file
echo "Reading current IAM policy for project..."
gcloud projects get-iam-policy "$PROJECT_ID" --format=json > "$TEMP_POLICY"

# 2. Merge Data Access log configurations using jq
echo "Merging Data Access log configurations..."
cat "$TEMP_POLICY" | jq '
  .auditConfigs //= [] |
  if (.auditConfigs | map(.service == "discoveryengine.googleapis.com") | any) then
    .auditConfigs |= map(
      if (.service == "discoveryengine.googleapis.com") then
        .auditLogConfigs |= (. + [{"logType": "DATA_READ"}, {"logType": "DATA_WRITE"}] | unique_by(.logType))
      else . end
    )
  else
    .auditConfigs += [{
      "service": "discoveryengine.googleapis.com",
      "auditLogConfigs": [
        {"logType": "DATA_READ"},
        {"logType": "DATA_WRITE"}
      ]
    }]
  end
' > "$TEMP_UPDATED"

# 3. Apply updated IAM policy
echo "Applying updated IAM policy..."
gcloud projects set-iam-policy "$PROJECT_ID" "$TEMP_UPDATED" > /dev/null
rm -f "$TEMP_POLICY" "$TEMP_UPDATED"

# Step 2: Apply NotebookLM customer observability patch
echo "[2/7] Applying NotebookLM customer observability patch..."
curl -s -X PATCH \
-H "Authorization: Bearer $(gcloud auth print-access-token)" \
-H "Content-Type: application/json" \
-H "X-Goog-User-Project: $PROJECT_ID" \
"https://$NBLM_LOCATION-discoveryengine.googleapis.com/v1alpha/projects/$PROJECT_ID?updateMask=customerProvidedConfig.notebooklmConfig.observabilityConfig" \
-d '{
  "customerProvidedConfig": {
    "notebooklmConfig": {
      "observabilityConfig": {
        "observabilityEnabled": true,
        "sensitiveLoggingEnabled": true
      }
    }
  }
}' > /dev/null

echo "Verifying that customer config observability is enabled (up to 5 retries)..."
MAX_RETRIES=5
RETRY_COUNT=0
OBSERVABILITY_STATUS="false"

while [[ "$RETRY_COUNT" -lt "$MAX_RETRIES" ]]; do
  OBSERVABILITY_STATUS=$(curl -s -X GET \
  -H "Authorization: Bearer $(gcloud auth print-access-token)" \
  -H "X-Goog-User-Project: $PROJECT_ID" \
  "https://$NBLM_LOCATION-discoveryengine.googleapis.com/v1alpha/projects/$PROJECT_ID" | jq -r '.customerProvidedConfig.notebooklmConfig.observabilityConfig.observabilityEnabled // "false"')

  if [[ "$OBSERVABILITY_STATUS" == "true" ]]; then
    break
  fi

  RETRY_COUNT=$((RETRY_COUNT + 1))
  echo "Observability not yet enabled. Retrying in 5 seconds... ($RETRY_COUNT/$MAX_RETRIES)"
  sleep 5
done

if [[ "$OBSERVABILITY_STATUS" != "true" ]]; then
  echo "Error: Customer config was not updated properly. Status: $OBSERVABILITY_STATUS"
  exit 1
fi
echo "Verified: Observability settings correctly patched to true."

# Step 3: Create dataset
echo "[3/7] Creating BigQuery Dataset: $BQ_DATASET in $BQ_LOCATION..."
bq mk --project_id="$PROJECT_ID" --location="$BQ_LOCATION" "$BQ_DATASET" || echo "Dataset already exists, continuing..."

# Step 4: Create or Update the Log Sink
echo "[4/7] Creating/Updating Log Sink: $SINK_NAME..."
if ! gcloud logging sinks create "$SINK_NAME" \
  "bigquery.googleapis.com/projects/$PROJECT_ID/datasets/$BQ_DATASET" \
  --project="$PROJECT_ID" \
  --log-filter='(resource.type="audited_resource" AND protoPayload.serviceName="discoveryengine.googleapis.com" AND protoPayload.methodName:("GetNotebook" OR "GetAudioOverview" OR "GetArtifact" OR "GenerateNotebookGuide" OR "GenerateFreeFormStreamed" OR "CreateNote")) OR (resource.labels.service="google.cloud.notebooklm.v1main.NotebookService" AND jsonPayload.response.title:*)' \
  --use-partitioned-tables \
  --description="Captures NotebookLM users activity analytics" 2>/dev/null; then
  echo "Sink already exists, updating configuration..."
  gcloud logging sinks update "$SINK_NAME" \
    "bigquery.googleapis.com/projects/$PROJECT_ID/datasets/$BQ_DATASET" \
    --project="$PROJECT_ID" \
    --log-filter='(resource.type="audited_resource" AND protoPayload.serviceName="discoveryengine.googleapis.com" AND protoPayload.methodName:("GetNotebook" OR "GetAudioOverview" OR "GetArtifact" OR "GenerateNotebookGuide" OR "GenerateFreeFormStreamed" OR "CreateNote")) OR (resource.labels.service="google.cloud.notebooklm.v1main.NotebookService" AND jsonPayload.response.title:*)' \
    --description="Captures NotebookLM users activity analytics"
fi

# Step 5: Grant IAM permissions to Sink service account
echo "[5/7] Fetching Sink Service Account and granting BigQuery Data Editor..."
SINK_SA=$(gcloud logging sinks describe "$SINK_NAME" \
  --format="value(writerIdentity)" \
  --project="$PROJECT_ID")

gcloud projects add-iam-policy-binding "$PROJECT_ID" \
  --member="$SINK_SA" \
  --role=roles/bigquery.dataEditor > /dev/null

# Step 6: Create matching View
echo "[6/7] Creating Unified BigQuery View in location $BQ_LOCATION..."
if BQ_ERR=$(bq mk --project_id="$PROJECT_ID" \
--location="$BQ_LOCATION" \
--use_legacy_sql=false \
--view "WITH TitleMap AS (SELECT REGEXP_EXTRACT(jsonPayload.response.name, r'notebooks/([^/]+)') as notebook_id, MAX(NULLIF(jsonPayload.response.title, '')) as notebook_title FROM \`$PROJECT_ID.$BQ_DATASET.discoveryengine_googleapis_com_notebooklm_enterprise_user_activity\` GROUP BY 1), AuditActivity AS (SELECT timestamp, REGEXP_EXTRACT(protopayload_auditlog.resourceName, r'notebooks/([^/]+)') as notebook_id, protopayload_auditlog.methodName as method, protopayload_auditlog.authenticationInfo.principalEmail as user_email, COALESCE(operation.first, false) as is_first FROM \`$PROJECT_ID.$BQ_DATASET.cloudaudit_googleapis_com_data_access\` WHERE protopayload_auditlog.methodName LIKE '%GetNotebook%' OR protopayload_auditlog.methodName LIKE '%GetAudioOverview%' OR protopayload_auditlog.methodName LIKE '%GetArtifact%' OR protopayload_auditlog.methodName LIKE '%GenerateNotebookGuide%' OR protopayload_auditlog.methodName LIKE '%GenerateFreeFormStreamed%' OR protopayload_auditlog.methodName LIKE '%CreateNote%') SELECT a.timestamp, COALESCE(m.notebook_title, a.notebook_id, 'Unnamed Notebook') as notebook_display_name, a.method, a.user_email, a.is_first, a.notebook_id FROM AuditActivity a LEFT JOIN TitleMap m ON a.notebook_id = m.notebook_id" \
"$PROJECT_ID:$BQ_DATASET.$BQ_VIEW" 2>&1); then
  :
else
  BQ_ERR_LOWER=$(echo "$BQ_ERR" | tr '[:upper:]' '[:lower:]')
  if [[ "$BQ_ERR_LOWER" == *"already exists"* ]]; then
    echo "View already exists, continuing..."
  elif [[ "$BQ_ERR_LOWER" == *"not found"* ]]; then
    echo "USER ACTION REQUIRED: View creation skipped because underlying audit log tables do not exist yet."
    echo "To generate the required tables, open NotebookLM, open a Notebook, play an Audio Overview, or ask chat questions."
    echo "Once you generate your first user activity logs, wait a few minutes for the logs to propagate to BigQuery, then just re-run this deploy script again."
    exit 1
  else
    echo "Error creating view: $BQ_ERR"
    exit 1
  fi
fi

echo "=== Deployment Complete ==="
echo ""
echo "To see data in the view, run: ./test_view.sh"
echo "Or view it directly in BigQuery Studio: https://console.cloud.google.com/bigquery?project=$PROJECT_ID&ws=!1m5!1m4!4m3!1s$PROJECT_ID!2s$BQ_DATASET!3s$BQ_VIEW"