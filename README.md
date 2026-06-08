# NotebookLM Enterprise Usage Dashboard

This tool automates the deployment of an observability pipeline for **NotebookLM Enterprise**. It captures user activity logs, routes them to BigQuery, and creates a unified analytical view for tracking notebook interactions, user engagement, and feature usage.

## 🚀 Overview

The pipeline operates in four main stages:
1.  **Log Enablement:** Configures Data Access logs for the Discovery Engine API.
2.  **Observability Patch:** Enables specific NotebookLM Enterprise observability settings via API.
3.  **Log Sink:** Creates a Cloud Logging Sink to export matching activity logs to BigQuery partitioned tables.
4.  **Analytical View:** Creates a BigQuery View that joins audit logs with user activity data to provide a human-readable dashboard source.

## 🛠 Prerequisites

Before deploying, ensure you have:
*   **Google Cloud Project:** An active project with billing enabled.
*   **Permissions:** `Owner` or `Editor` role on the project.
*   **NotebookLM Enterprise:** Your project must be enabled for NotebookLM Enterprise.
*   **Initial Activity (Critical):** BigQuery tables are created **only after the first log arrives**. You must interact with NotebookLM Enterprise(e.g., open a notebook, ask a question) *after* the sink is created but *before* the final view can be successfully generated.

## 📦 Deployment Instructions

### 1. Configure the Environment
Create a `.env` file in the root directory (use the following as a template):

```bash
PROJECT_ID="your-project-id"
BQ_LOCATION="EU"             # e.g., US or EU
NBLM_LOCATION="global"       # Usually global
SINK_NAME="sink-nblme"
BQ_DATASET="bq_dataset_nblme"
BQ_VIEW="bq_view_nblme"
```

### 2. Run the Deployment Script
Execute the deployment script to set up the infrastructure:

```bash
chmod +x deploy.sh
./deploy.sh
```

### 3. Generate Initial Logs
If the script pauses at Step 6 (View Creation), it is because the BigQuery tables do not exist yet.
1.  Open NotebookLM Enterprise
2.  Perform an action: **Create a Note**, **Generate an Audio Overview**, or **Chat with a Notebook**.
3.  Wait **1-2 minutes** for the logs to propagate to BigQuery.

### 4. Finalize Deployment
Re-run the deployment script to create the BigQuery View once the tables are present:

```bash
./deploy.sh
```

## 📊 Verification

Once deployed, you can verify the data is flowing correctly by running the test script:

```bash
chmod +x test_view.sh
./test_view.sh
```

This will display the latest 3 entries from your analytical view, including:
*   `timestamp`: When the action occurred.
*   `notebook_display_name`: The title of the notebook (falls back to UUID if unnamed).
*   `method`: The specific action taken (e.g., `GetAudioOverview`).
*   `user_email`: The person who performed the action.

## 🛡 Security & Privacy
**Important Notice:** This tool is provided as a reference example for achieving observability in NotebookLM Enterprise. 

*   **Review Required:** You should always perform a comprehensive code and security review before deploying this in a production environment.
*   **As-Is:** The code is provided "as-is" without any warranties.
*   **Access Control:** Ensure that only authorized team members have access to the BigQuery dataset, the resulting analytical views, and the raw logs. Strict IAM controls are necessary to prevent unauthorized data leakage or exposure of sensitive user activity.
*   **Logging:** This tool enables **Data Access Logs** and **Sensitive Logging**. Ensure your organization's privacy policy and compliance standards align with this level of logging.
