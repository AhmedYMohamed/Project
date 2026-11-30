<#
.SYNOPSIS
    Provision all Azure resources required for the MoI Digital Reporting System.
.DESCRIPTION
    Creates:
      1. Resource Group & User-Assigned Managed Identity
      2. Azure Container Registry (ACR)
      3. Azure App Service Plan (Linux) & Web App for Containers
      4. Azure Storage Account & Blob Container ('report-attachments')
      5. Azure SQL Server & 2 Databases: OLTP ('moi-ops') and OLAP ('moi-al')
      6. Azure AI Services (for Llama / Azure AI Foundry & Speech)
      7. Azure Data Factory (for ETL pipelines)
      8. Azure Service Bus Namespace & Queue (discovered in app/core/config.py)
      9. Azure Key Vault + populates all secrets expected by app/core/config.py
#>

$ErrorActionPreference = "Stop"

# ==============================================================================
# 1. Configuration Variables (Customize these before running)
# ==============================================================================
$LOCATION = "israelcentral"
$SQL_LOCATION = "israelcentral"
$APP_LOCATION = "israelcentral"
$RESOURCE_GROUP = "rg-moi-reporting-prod"
$PREFIX = "moi"
$UNIQUE_SUFFIX = Get-Random -Minimum 1000 -Maximum 9999

$IDENTITY_NAME = "$PREFIX-uami-$UNIQUE_SUFFIX"
$ACR_NAME = "${PREFIX}acr${UNIQUE_SUFFIX}"
$APP_PLAN_NAME = "$PREFIX-asp-$UNIQUE_SUFFIX"
$WEB_APP_NAME = "$PREFIX-api-$UNIQUE_SUFFIX"
$STORAGE_ACCOUNT = "${PREFIX}storage${UNIQUE_SUFFIX}"
$BLOB_CONTAINER = "report-attachments"
$SQL_SERVER_NAME = "$PREFIX-sql-$UNIQUE_SUFFIX"
$SQL_ADMIN_USER = "moiadmin"
$SQL_ADMIN_PASS = "YourStrong!Passw0rd#2026" # Change in production!
$DB_OLTP_NAME = "moi-ops"
$DB_OLAP_NAME = "moi-al"
$AI_SERVICE_NAME = "$PREFIX-ai-services-$UNIQUE_SUFFIX"
$SPEECH_NAME = "$PREFIX-speech-$UNIQUE_SUFFIX"
$ADF_NAME = "$PREFIX-adf-$UNIQUE_SUFFIX"
$SERVICE_BUS_NS = "$PREFIX-sb-$UNIQUE_SUFFIX"
$SERVICE_BUS_QUEUE = "reports-hot-path"
$KEY_VAULT_NAME = "$PREFIX-kv-$UNIQUE_SUFFIX"

Write-Host ">>> Logging into Azure (if not already logged in)..." -ForegroundColor Cyan
az account show 2>$null | Out-Null
if ($LASTEXITCODE -ne 0) {
    az login
    if ($LASTEXITCODE -ne 0) { throw "Azure login failed." }
}

# Allow automatic extension installation (e.g., datafactory) without prompts
az config set extension.use_dynamic_install=yes_without_prompt 2>$null | Out-Null
az config set extension.dynamic_install_allow_preview=true 2>$null | Out-Null

# Register required Azure Resource Providers (needed on new subscriptions)
Write-Host ">>> Registering required Azure Resource Providers..." -ForegroundColor Cyan
$PROVIDERS = @(
    "Microsoft.ManagedIdentity",
    "Microsoft.ContainerRegistry",
    "Microsoft.Web",
    "Microsoft.Storage",
    "Microsoft.Sql",
    "Microsoft.CognitiveServices",
    "Microsoft.DataFactory",
    "Microsoft.ServiceBus",
    "Microsoft.KeyVault"
)
foreach ($p in $PROVIDERS) {
    az provider register --namespace $p --wait | Out-Null
}

# ==============================================================================
# 2. Resource Group & Managed Identity
# ==============================================================================
Write-Host ">>> Creating Resource Group: $RESOURCE_GROUP" -ForegroundColor Cyan
az group create --name $RESOURCE_GROUP --location $LOCATION | Out-Null

Write-Host ">>> Creating User-Assigned Managed Identity: $IDENTITY_NAME" -ForegroundColor Cyan
$IDENTITY_JSON = az identity create --name $IDENTITY_NAME --resource-group $RESOURCE_GROUP --location $LOCATION | ConvertFrom-Json
$IDENTITY_ID = $IDENTITY_JSON.id
$IDENTITY_CLIENT_ID = $IDENTITY_JSON.clientId
$IDENTITY_PRINCIPAL = $IDENTITY_JSON.principalId

# ==============================================================================
# 3. Azure Container Registry & App Service (Web Service)
# ==============================================================================
Write-Host ">>> Creating Azure Container Registry: $ACR_NAME" -ForegroundColor Cyan
az acr create --resource-group $RESOURCE_GROUP --name $ACR_NAME --sku Basic --admin-enabled true | Out-Null

Write-Host ">>> Creating App Service Plan (Linux): $APP_PLAN_NAME" -ForegroundColor Cyan
az appservice plan create --name $APP_PLAN_NAME --resource-group $RESOURCE_GROUP --location $APP_LOCATION --is-linux --sku B1 | Out-Null
if ($LASTEXITCODE -ne 0) { throw "Failed to create App Service Plan $APP_PLAN_NAME" }

Write-Host ">>> Creating Web App: $WEB_APP_NAME" -ForegroundColor Cyan
az webapp create `
    --resource-group $RESOURCE_GROUP `
    --plan $APP_PLAN_NAME `
    --name $WEB_APP_NAME `
    --deployment-container-image-name "$ACR_NAME.azurecr.io/moi-api:latest" | Out-Null

# Assign Managed Identity to Web App
az webapp identity assign --resource-group $RESOURCE_GROUP --name $WEB_APP_NAME --identities $IDENTITY_ID | Out-Null

# Configure Web App Settings (matches app/core/config.py)
az webapp config appsettings set --resource-group $RESOURCE_GROUP --name $WEB_APP_NAME --settings `
    WEBSITES_PORT=8000 `
    ENVIRONMENT="production" `
    DEBUG="false" `
    AZURE_KEY_VAULT_NAME=$KEY_VAULT_NAME `
    AZURE_CLIENT_ID=$IDENTITY_CLIENT_ID `
    AZURE_SPEECH_REGION=$LOCATION | Out-Null

# ==============================================================================
# 4. Azure Blob Storage
# ==============================================================================
Write-Host ">>> Creating Storage Account: $STORAGE_ACCOUNT" -ForegroundColor Cyan
az storage account create `
    --name $STORAGE_ACCOUNT `
    --resource-group $RESOURCE_GROUP `
    --location $LOCATION `
    --sku Standard_LRS `
    --kind StorageV2 | Out-Null

$STORAGE_CONN_STR = az storage account show-connection-string --name $STORAGE_ACCOUNT --resource-group $RESOURCE_GROUP --query connectionString -o tsv

Write-Host ">>> Creating Blob Container: $BLOB_CONTAINER" -ForegroundColor Cyan
az storage container create --name $BLOB_CONTAINER --connection-string $STORAGE_CONN_STR | Out-Null

# ==============================================================================
# 5. Azure SQL Server & 2 Databases (OLTP + OLAP)
# ==============================================================================
Write-Host ">>> Creating Azure SQL Server: $SQL_SERVER_NAME" -ForegroundColor Cyan
az sql server create `
    --name $SQL_SERVER_NAME `
    --resource-group $RESOURCE_GROUP `
    --location $SQL_LOCATION `
    --admin-user $SQL_ADMIN_USER `
    --admin-password $SQL_ADMIN_PASS | Out-Null
if ($LASTEXITCODE -ne 0) { throw "Failed to create Azure SQL Server $SQL_SERVER_NAME in $SQL_LOCATION" }

# Allow Azure Services (App Service, Data Factory) to access SQL Server
az sql server firewall-rule create `
    --resource-group $RESOURCE_GROUP `
    --server $SQL_SERVER_NAME `
    --name "AllowAzureServices" `
    --start-ip-address 0.0.0.0 `
    --end-ip-address 0.0.0.0 | Out-Null

Write-Host ">>> Creating OLTP Database: $DB_OLTP_NAME" -ForegroundColor Cyan
az sql db create `
    --resource-group $RESOURCE_GROUP `
    --server $SQL_SERVER_NAME `
    --name $DB_OLTP_NAME `
    --service-objective Basic | Out-Null

Write-Host ">>> Creating OLAP Database: $DB_OLAP_NAME" -ForegroundColor Cyan
az sql db create `
    --resource-group $RESOURCE_GROUP `
    --server $SQL_SERVER_NAME `
    --name $DB_OLAP_NAME `
    --service-objective Basic | Out-Null

$SQL_HOT_CONN = "Driver={ODBC Driver 18 for SQL Server};Server=tcp:$SQL_SERVER_NAME.database.windows.net,1433;Database=$DB_OLTP_NAME;Uid=$SQL_ADMIN_USER;Pwd=$SQL_ADMIN_PASS;Encrypt=yes;TrustServerCertificate=no;Connection Timeout=30;"
$SQL_COLD_CONN = "Driver={ODBC Driver 18 for SQL Server};Server=tcp:$SQL_SERVER_NAME.database.windows.net,1433;Database=$DB_OLAP_NAME;Uid=$SQL_ADMIN_USER;Pwd=$SQL_ADMIN_PASS;Encrypt=yes;TrustServerCertificate=no;Connection Timeout=30;"

# ==============================================================================
# 6. Azure AI Services (Llama / AI Foundry) & Azure Speech
# ==============================================================================
Write-Host ">>> Creating Azure AI Services (for Llama / Model Inference): $AI_SERVICE_NAME" -ForegroundColor Cyan
az cognitiveservices account create `
    --name $AI_SERVICE_NAME `
    --resource-group $RESOURCE_GROUP `
    --kind AIServices `
    --sku S0 `
    --location $LOCATION `
    --yes | Out-Null

$AI_ENDPOINT = az cognitiveservices account show --name $AI_SERVICE_NAME --resource-group $RESOURCE_GROUP --query properties.endpoint -o tsv
$AI_KEY = az cognitiveservices account keys list --name $AI_SERVICE_NAME --resource-group $RESOURCE_GROUP --query key1 -o tsv

Write-Host ">>> Creating Azure Speech Service: $SPEECH_NAME" -ForegroundColor Cyan
az cognitiveservices account create `
    --name $SPEECH_NAME `
    --resource-group $RESOURCE_GROUP `
    --kind SpeechServices `
    --sku S0 `
    --location $LOCATION `
    --yes | Out-Null

$SPEECH_KEY = az cognitiveservices account keys list --name $SPEECH_NAME --resource-group $RESOURCE_GROUP --query key1 -o tsv

# ==============================================================================
# 7. Azure Data Factory
# ==============================================================================
Write-Host ">>> Creating Azure Data Factory: $ADF_NAME" -ForegroundColor Cyan
az datafactory create `
    --resource-group $RESOURCE_GROUP `
    --factory-name $ADF_NAME `
    --location $LOCATION | Out-Null

# ==============================================================================
# 8. Azure Service Bus (Hot Path Queue)
# ==============================================================================
Write-Host ">>> Creating Azure Service Bus Namespace & Queue: $SERVICE_BUS_NS" -ForegroundColor Cyan
az servicebus namespace create `
    --resource-group $RESOURCE_GROUP `
    --name $SERVICE_BUS_NS `
    --location $LOCATION `
    --sku Basic | Out-Null

az servicebus queue create `
    --resource-group $RESOURCE_GROUP `
    --namespace-name $SERVICE_BUS_NS `
    --name $SERVICE_BUS_QUEUE | Out-Null

$SB_CONN_STR = az servicebus namespace authorization-rule keys list `
    --resource-group $RESOURCE_GROUP `
    --namespace-name $SERVICE_BUS_NS `
    --name RootManageSharedAccessKey `
    --query primaryConnectionString -o tsv

# ==============================================================================
# 9. Azure Key Vault & Secret Population
# ==============================================================================
Write-Host ">>> Creating Azure Key Vault: $KEY_VAULT_NAME" -ForegroundColor Cyan
az keyvault create `
    --name $KEY_VAULT_NAME `
    --resource-group $RESOURCE_GROUP `
    --location $LOCATION `
    --enable-rbac-authorization false | Out-Null

# Grant Managed Identity access to read secrets
az keyvault set-policy `
    --name $KEY_VAULT_NAME `
    --object-id $IDENTITY_PRINCIPAL `
    --secret-permissions get list | Out-Null

# Generate a random JWT secret key
$JWT_SECRET = -join ((65..90) + (97..122) + (48..57) | Get-Random -Count 32 | ForEach-Object { [char]$_ })

Write-Host ">>> Populating Key Vault Secrets (matching app/core/config.py)..." -ForegroundColor Cyan
az keyvault secret set --vault-name $KEY_VAULT_NAME --name "sql-hot-connection-string"          --value $SQL_HOT_CONN | Out-Null
az keyvault secret set --vault-name $KEY_VAULT_NAME --name "sql-cold-connection-string"         --value $SQL_COLD_CONN | Out-Null
az keyvault secret set --vault-name $KEY_VAULT_NAME --name "blob-storage-connection-string"     --value $STORAGE_CONN_STR | Out-Null
az keyvault secret set --vault-name $KEY_VAULT_NAME --name "azure-service-bus-connection-string" --value $SB_CONN_STR | Out-Null
az keyvault secret set --vault-name $KEY_VAULT_NAME --name "azure-speech-key"                   --value $SPEECH_KEY | Out-Null
az keyvault secret set --vault-name $KEY_VAULT_NAME --name "azure-ml-api-key"                   --value $AI_KEY | Out-Null
az keyvault secret set --vault-name $KEY_VAULT_NAME --name "secret-key"                         --value $JWT_SECRET | Out-Null
az keyvault secret set --vault-name $KEY_VAULT_NAME --name "azure-openai-endpoint"              --value $AI_ENDPOINT | Out-Null
az keyvault secret set --vault-name $KEY_VAULT_NAME --name "azure-openai-key"                   --value $AI_KEY | Out-Null
az keyvault secret set --vault-name $KEY_VAULT_NAME --name "azure-openai-deployment"            --value "llama-3-1" | Out-Null

# ==============================================================================
# 10. Deploy Database Schemas (100% Aligned with app/models + ETL)
# ==============================================================================
Write-Host ">>> Deploying SQL Schemas to $DB_OLTP_NAME and $DB_OLAP_NAME..." -ForegroundColor Cyan
$MY_IP = (Invoke-RestMethod -Uri "https://api.ipify.org")
az sql server firewall-rule create `
    --resource-group $RESOURCE_GROUP `
    --server $SQL_SERVER_NAME `
    --name "TempDeployClientIP" `
    --start-ip-address $MY_IP `
    --end-ip-address $MY_IP | Out-Null

$env:SQLALCHEMY_DATABASE_URI_OPS = $SQL_HOT_CONN
$env:SQLALCHEMY_DATABASE_URI_ANALYTICS = $SQL_COLD_CONN
$env:ENVIRONMENT = "production"
$env:PYTHONPATH = (Get-Location).Path

Write-Host ">>> Creating tables from SQLAlchemy models (app/models)..." -ForegroundColor Cyan
python -c "from app.core.database import BaseOps, BaseAnalytics, engine_ops, engine_analytics; import app.models; BaseOps.metadata.create_all(bind=engine_ops); BaseAnalytics.metadata.create_all(bind=engine_analytics); print('SQLAlchemy tables created successfully.')"
if ($LASTEXITCODE -ne 0) {
    Write-Warning "SQLAlchemy schema creation failed (ensure 'ODBC Driver 18 for SQL Server' is installed locally)."
}
else {
    Write-Host ">>> Running ETL schema additions (database/deploy_schemas.py)..." -ForegroundColor Cyan
    python database/deploy_schemas.py
}

az sql server firewall-rule delete `
    --resource-group $RESOURCE_GROUP `
    --server $SQL_SERVER_NAME `
    --name "TempDeployClientIP" | Out-Null

Write-Host ""
Write-Host "==============================================================================" -ForegroundColor Green
Write-Host " Azure Provisioning & Schema Deployment Complete!" -ForegroundColor Green
Write-Host "==============================================================================" -ForegroundColor Green
Write-Host "Resource Group   : $RESOURCE_GROUP"
Write-Host "Web App URL      : https://$WEB_APP_NAME.azurewebsites.net"
Write-Host "ACR Login Server : $ACR_NAME.azurecr.io"
Write-Host "Key Vault        : $KEY_VAULT_NAME"
Write-Host "SQL Server       : $SQL_SERVER_NAME.database.windows.net (DBs: $DB_OLTP_NAME, $DB_OLAP_NAME)"
Write-Host "Storage Account  : $STORAGE_ACCOUNT (Container: $BLOB_CONTAINER)"
Write-Host "Data Factory     : $ADF_NAME"
Write-Host "AI Services      : $AI_SERVICE_NAME (Deploy Llama 3.1 in Azure AI Foundry portal)"
Write-Host "Service Bus      : $SERVICE_BUS_NS (Queue: $SERVICE_BUS_QUEUE)"
Write-Host ""
Write-Host "Next Steps:" -ForegroundColor Yellow
Write-Host "1. Build & push your Docker image to ACR: az acr build --registry $ACR_NAME --image moi-api:latest ."
Write-Host "2. Deploy your Llama 3.1 model in Azure AI Foundry and update 'azure-openai-deployment' / 'AZURE_ML_ENDPOINT' if needed."
