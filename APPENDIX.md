# APPENDIX: Ministry of Interior (MoI) Digital Reporting System

---

## APPENDIX A: Database Schemas & Data Definition Language (DDL)

This appendix provides the authoritative Data Definition Language (DDL) scripts for both operational (OLTP) and analytical (OLAP) database instances in Azure SQL Database.

### A.1 Operations Database Schema (`MoI_Reporting_Ops_DB`)

The transactional database follows a 3rd Normal Form (3NF) relational design, optimized for high-concurrency write workloads and indexed lookup speed.

```sql
-- =========================================================================
-- OPERATIONS DATABASE SCHEMA (OLTP)
-- =========================================================================

-- 1. ETL Watermark Tracking Table
CREATE TABLE [dbo].[ETL_Watermark] (
    [TableName] NVARCHAR(100) NOT NULL PRIMARY KEY,
    [LastExtractedValue] DATETIME2(7) NOT NULL,
    [UpdatedAt] DATETIME2(7) NOT NULL DEFAULT GETUTCDATE()
);

-- Initialize Watermark for Incremental Extraction
INSERT INTO [dbo].[ETL_Watermark] ([TableName], [LastExtractedValue])
VALUES ('Report', '1900-01-01 00:00:00');

-- 2. User Table (Citizens, Lawyers, Officers, Admins)
CREATE TABLE [dbo].[User] (
    [userId] NVARCHAR(450) NOT NULL PRIMARY KEY,
    [isAnonymous] BIT NOT NULL DEFAULT 0,
    [createdAt] DATETIME2(7) NOT NULL DEFAULT GETUTCDATE(),
    [role] NVARCHAR(50) NOT NULL CHECK ([role] IN ('citizen', 'officer', 'admin', 'lawyer')),
    [email] NVARCHAR(256) NULL,
    [phoneNumber] NVARCHAR(20) NULL,
    [hashedDeviceId] NVARCHAR(256) NULL,
    [hashedNationalId] NVARCHAR(256) NULL,
    [syndicateId] NVARCHAR(100) NULL,
    [digitalSignatureUrl] NVARCHAR(2048) NULL,
    [fcmToken] NVARCHAR(500) NULL
);

-- Index for Hashed National ID Lookup (Filtered Non-Clustered Index)
CREATE NONCLUSTERED INDEX [IX_User_HashedNationalId] 
ON [dbo].[User] ([hashedNationalId]) 
WHERE [hashedNationalId] IS NOT NULL;

-- 3. Incident Report Table
CREATE TABLE [dbo].[Report] (
    [reportId] NVARCHAR(450) NOT NULL PRIMARY KEY,
    [title] NVARCHAR(500) NOT NULL,
    [descriptionText] NVARCHAR(MAX) NOT NULL,
    [locationRaw] NVARCHAR(2048) NULL,
    [latitude] FLOAT NULL,
    [longitude] FLOAT NULL,
    [status] NVARCHAR(50) NOT NULL DEFAULT 'Submitted'
        CHECK ([status] IN ('Submitted', 'Assigned', 'InProgress', 'Resolved', 'Rejected', 'PendingLawyerReview', 'ReturnedToCitizen')),
    [categoryId] NVARCHAR(100) NOT NULL,
    [aiConfidence] FLOAT NULL,
    [createdAt] DATETIME2(7) NOT NULL DEFAULT GETUTCDATE(),
    [updatedAt] DATETIME2(7) NOT NULL DEFAULT GETUTCDATE(),
    [userId] NVARCHAR(450) NULL FOREIGN KEY REFERENCES [dbo].[User]([userId]),
    [lawyerId] NVARCHAR(450) NULL FOREIGN KEY REFERENCES [dbo].[User]([userId]),
    [transcribedVoiceText] NVARCHAR(MAX) NULL,
    [officerNote] NVARCHAR(MAX) NULL,
    [lawyerSignature] NVARCHAR(MAX) NULL,
    [lawyerFeedback] NVARCHAR(MAX) NULL,
    [isUrgentEscalation] BIT NOT NULL DEFAULT 0
);

-- Indexes for Status, User, Lawyer, and Category Filtering
CREATE NONCLUSTERED INDEX [IX_Report_Status] ON [dbo].[Report] ([status]) INCLUDE ([createdAt], [categoryId]);
CREATE NONCLUSTERED INDEX [IX_Report_UserId] ON [dbo].[Report] ([userId]);
CREATE NONCLUSTERED INDEX [IX_Report_LawyerId] ON [dbo].[Report] ([lawyerId]) WHERE [lawyerId] IS NOT NULL;
CREATE NONCLUSTERED INDEX [IX_Report_UpdatedAt] ON [dbo].[Report] ([updatedAt]);

-- 4. Evidence Attachments Table
CREATE TABLE [dbo].[Attachment] (
    [attachmentId] NVARCHAR(450) NOT NULL PRIMARY KEY,
    [reportId] NVARCHAR(450) NOT NULL FOREIGN KEY REFERENCES [dbo].[Report]([reportId]) ON DELETE CASCADE,
    [blobStorageUri] NVARCHAR(2048) NOT NULL,
    [mimeType] NVARCHAR(100) NOT NULL,
    [fileType] NVARCHAR(50) NOT NULL CHECK ([fileType] IN ('image', 'video', 'audio')),
    [fileSizeBytes] BIGINT NOT NULL CHECK ([fileSizeBytes] > 0)
);

CREATE NONCLUSTERED INDEX [IX_Attachment_ReportId] ON [dbo].[Attachment] ([reportId]);

-- 5. Encrypted Client-Lawyer Chat Messages Table
CREATE TABLE [dbo].[ReportMessage] (
    [messageId] NVARCHAR(450) NOT NULL PRIMARY KEY,
    [reportId] NVARCHAR(450) NOT NULL FOREIGN KEY REFERENCES [dbo].[Report]([reportId]) ON DELETE CASCADE,
    [senderId] NVARCHAR(450) NOT NULL FOREIGN KEY REFERENCES [dbo].[User]([userId]),
    [senderRole] NVARCHAR(50) NOT NULL,
    [messageText] NVARCHAR(MAX) NOT NULL,
    [createdAt] DATETIME2(7) NOT NULL DEFAULT GETUTCDATE()
);

CREATE NONCLUSTERED INDEX [IX_ReportMessage_ReportId] ON [dbo].[ReportMessage] ([reportId], [createdAt]);
```

---

### A.2 Analytical Database Schema (`MoI_Reporting_Analytics_DB`)

The analytical database implements a two-tier Star Schema with isolated `[hot]` (last 90 days active queries) and `[cold]` (historical archived data) schemas.

```sql
-- =========================================================================
-- ANALYTICS DATABASE SCHEMA (OLAP)
-- =========================================================================

CREATE SCHEMA [hot];
GO
CREATE SCHEMA [cold];
GO

-- 1. Hot Fact Table (Active Operational Window: 0 to 90 days)
CREATE TABLE [hot].[Fact_Reports] (
    [reportId] NVARCHAR(450) NOT NULL,
    [title] NVARCHAR(500) NOT NULL,
    [descriptionText] NVARCHAR(MAX) NOT NULL,
    [locationRaw] NVARCHAR(2048) NULL,
    [status] NVARCHAR(50) NOT NULL,
    [categoryId] NVARCHAR(100) NOT NULL,
    [aiConfidence] FLOAT NULL,
    [createdAt] DATETIME2(7) NOT NULL,
    [updatedAt] DATETIME2(7) NOT NULL,
    [userId] NVARCHAR(450) NULL,
    [userRole] NVARCHAR(50) NULL,
    [isAnonymous] BIT NULL,
    [attachmentCount] INT NOT NULL DEFAULT 0,
    [transcribedVoiceText] NVARCHAR(MAX) NULL,
    [ExtractedAt] DATETIME2(7) NOT NULL DEFAULT GETUTCDATE(),
    CONSTRAINT [PK_Hot_Fact_Reports] PRIMARY KEY CLUSTERED ([reportId])
);

CREATE NONCLUSTERED INDEX [IX_Hot_CreatedAt] ON [hot].[Fact_Reports] ([createdAt]) INCLUDE ([status], [categoryId]);
CREATE NONCLUSTERED INDEX [IX_Hot_Status] ON [hot].[Fact_Reports] ([status]) INCLUDE ([categoryId], [createdAt]);
CREATE NONCLUSTERED INDEX [IX_Hot_Category] ON [hot].[Fact_Reports] ([categoryId]) INCLUDE ([status], [createdAt]);
CREATE NONCLUSTERED INDEX [IX_Hot_UserRole] ON [hot].[Fact_Reports] ([userRole]) WHERE [userRole] IS NOT NULL;

-- 2. Cold Fact Table (Archived Data: > 90 days)
CREATE TABLE [cold].[Fact_Reports] (
    [reportId] NVARCHAR(450) NOT NULL,
    [title] NVARCHAR(500) NOT NULL,
    [status] NVARCHAR(50) NOT NULL,
    [categoryId] NVARCHAR(100) NOT NULL,
    [createdAt] DATETIME2(7) NOT NULL,
    [updatedAt] DATETIME2(7) NOT NULL,
    [userRole] NVARCHAR(50) NULL,
    [isAnonymous] BIT NULL,
    [attachmentCount] INT NOT NULL DEFAULT 0,
    [aiConfidence] FLOAT NULL,
    [ExtractedAt] DATETIME2(7) NOT NULL DEFAULT GETUTCDATE(),
    CONSTRAINT [PK_Cold_Fact_Reports] PRIMARY KEY CLUSTERED ([reportId])
);

CREATE NONCLUSTERED INDEX [IX_Cold_CreatedAt] ON [cold].[Fact_Reports] ([createdAt]) INCLUDE ([status], [categoryId]);
CREATE NONCLUSTERED INDEX [IX_Cold_Status] ON [cold].[Fact_Reports] ([status]);

-- 3. Unified View Across Active & Archived Tiers
CREATE VIEW [dbo].[vw_AllReports] AS
SELECT 
    [reportId], [title], [descriptionText], [locationRaw],
    [status], [categoryId], [aiConfidence],
    [createdAt], [updatedAt], [userId], [userRole],
    [isAnonymous], [attachmentCount], [transcribedVoiceText],
    'Hot' AS [DataTier]
FROM [hot].[Fact_Reports]
UNION ALL
SELECT 
    [reportId], [title], NULL AS [descriptionText], NULL AS [locationRaw],
    [status], [categoryId], [aiConfidence],
    [createdAt], [updatedAt], NULL AS [userId], [userRole],
    [isAnonymous], [attachmentCount], NULL AS [transcribedVoiceText],
    'Cold' AS [DataTier]
FROM [cold].[Fact_Reports];

-- 4. Analytical Dashboard Summary View
CREATE VIEW [dbo].[vw_Dashboard_Summary] AS
SELECT 
    [categoryId],
    [status],
    COUNT(*) AS [ReportCount],
    AVG([aiConfidence]) AS [AvgConfidence],
    MAX([createdAt]) AS [LatestReport]
FROM [dbo].[vw_AllReports]
GROUP BY [categoryId], [status];
```

---

### A.3 Stored Procedures & Watermark Maintenance

```sql
-- Procedure to Update Watermark Post-ETL Sync
CREATE PROCEDURE [dbo].[sp_UpdateWatermark]
    @TableName NVARCHAR(100),
    @NewWatermarkValue DATETIME2
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE [dbo].[ETL_Watermark]
    SET [LastExtractedValue] = @NewWatermarkValue,
        [UpdatedAt] = GETUTCDATE()
    WHERE [TableName] = @TableName;
END;
GO

-- Procedure for Automated 90-Day Hot-to-Cold Data Archival
CREATE PROCEDURE [dbo].[sp_ArchiveAndPurge90DayData]
AS
BEGIN
    SET NOCOUNT ON;

    -- Step 1: Copy records older than 90 days from hot to cold tier
    INSERT INTO [cold].[Fact_Reports] (
        [reportId], [title], [status], [categoryId], 
        [createdAt], [updatedAt], [userRole], 
        [isAnonymous], [attachmentCount], [aiConfidence], [ExtractedAt]
    )
    SELECT 
        [reportId], [title], [status], [categoryId], 
        [createdAt], [updatedAt], [userRole], 
        [isAnonymous], [attachmentCount], [aiConfidence], [ExtractedAt]
    FROM [hot].[Fact_Reports]
    WHERE [createdAt] < DATEADD(DAY, -90, GETUTCDATE())
      AND [reportId] NOT IN (SELECT [reportId] FROM [cold].[Fact_Reports]);

    -- Step 2: Purge archived records from hot tier
    DELETE FROM [hot].[Fact_Reports]
    WHERE [createdAt] < DATEADD(DAY, -90, GETUTCDATE());
END;
GO
```

---

## APPENDIX B: Complete REST API Endpoint Specification

The backend REST API is constructed with FastAPI 0.110+ (Python 3.11).

### B.1 Authentication Endpoints

| Method   | Endpoint                         | Access Role | Description                                                               |
| :------- | :------------------------------- | :---------- | :------------------------------------------------------------------------ |
| `POST` | `/api/v1/auth/register`        | Public      | Register new citizen account using 14-digit Egyptian National ID.         |
| `POST` | `/api/v1/auth/register/lawyer` | Public      | Register private advocate supplying Syndicate ID (`syndicateId`).       |
| `POST` | `/api/v1/auth/login`           | Public      | Authenticate user via National ID / Password, returning Bearer JWT token. |
| `POST` | `/api/v1/auth/anonymous`       | Public      | Generate guest session token for anonymous report filing.                 |

### B.2 Incident Reporting Endpoints

| Method   | Endpoint                        | Access Role     | Description                                                                                |
| :------- | :------------------------------ | :-------------- | :----------------------------------------------------------------------------------------- |
| `POST` | `/api/v1/reports/`            | Citizen         | Create report with title, description, GPS coordinates, media, and `sendToLawyer` flag.  |
| `GET`  | `/api/v1/reports/`            | Officer / Admin | Retrieve paginated list of reports with category & status filters.                         |
| `GET`  | `/api/v1/reports/me`          | Citizen         | Fetch incident reports submitted by the authenticated citizen.                             |
| `GET`  | `/api/v1/reports/{id}`        | All Roles       | Fetch detailed incident record (subject to authorization constraints).                     |
| `PUT`  | `/api/v1/reports/{id}/status` | Officer / Admin | Update report lifecycle status (`Assigned`, `InProgress`, `Resolved`, `Rejected`). |

### B.3 Lawyer & Advocate Portal Endpoints

| Method   | Endpoint                                 | Access Role      | Description                                                                                |
| :------- | :--------------------------------------- | :--------------- | :----------------------------------------------------------------------------------------- |
| `GET`  | `/api/v1/lawyer/reports`               | Lawyer           | List reports pending pre-filing legal review assigned to lawyer's Syndicate ID.            |
| `POST` | `/api/v1/lawyer/reports/{id}/action`   | Lawyer           | Submit legal review action (`approve`, `return`, `escalate`) with digital signature. |
| `GET`  | `/api/v1/lawyer/reports/{id}/messages` | Lawyer / Citizen | Retrieve private client-lawyer message thread for a report.                                |
| `POST` | `/api/v1/lawyer/reports/{id}/messages` | Lawyer / Citizen | Send private client-lawyer message for a report.                                           |

### B.4 AI Subsystem Endpoints

| Method   | Endpoint                     | Access Role | Description                                                                                 |
| :------- | :--------------------------- | :---------- | :------------------------------------------------------------------------------------------ |
| `POST` | `/api/v1/voice/transcribe` | Citizen     | Upload audio file (`.wav`, `.m4a`, `.mp3`) for Whisper Egyptian Arabic transcription. |
| `POST` | `/api/v1/chatbot/chat`     | Citizen     | Query LangChain + FAISS legal RAG chatbot with Egyptian Law corpus.                         |

### B.5 Officer Operations & Geospatial Endpoints

| Method  | Endpoint                            | Access Role | Description                                                                     |
| :------ | :---------------------------------- | :---------- | :------------------------------------------------------------------------------ |
| `GET` | `/api/v1/officer/reports/nearby`  | Officer     | Geospatial radius query filtering reports within `radius_deg` of coordinates. |
| `GET` | `/api/v1/officer/dashboard/stats` | Officer     | Fetch status counters directly from operational database.                       |
| `GET` | `/api/v1/officer/location/name`   | Officer     | Server-side reverse geocoding via cached OpenStreetMap Nominatim.               |

### B.6 Admin Analytics & Data Export Endpoints

| Method  | Endpoint                                       | Access Role | Description                                                        |
| :------ | :--------------------------------------------- | :---------- | :----------------------------------------------------------------- |
| `GET` | `/api/v1/admin/dashboard/stats`              | Admin       | Fetch high-level analytics KPIs across active and archived tiers.  |
| `GET` | `/api/v1/admin/analytics/export`             | Admin       | Download full incident report dataset in CSV format.               |
| `GET` | `/api/v1/admin/dashboard/hot/categorycount`  | Admin       | Category-status distribution matrix for active (hot) data tier.    |
| `GET` | `/api/v1/admin/dashboard/cold/categorycount` | Admin       | Category-status distribution matrix for archived (cold) data tier. |

---

## APPENDIX C: Azure Data Factory (ADF) Data Pipeline Specifications

### C.1 Incremental Sync Pipeline (`PL_Sync_Operations_To_Analytics`) JSON Definition

```json
{
  "name": "PL_Sync_Operations_To_Analytics",
  "properties": {
    "activities": [
      {
        "name": "Lookup_Old_Watermark",
        "type": "Lookup",
        "typeProperties": {
          "source": {
            "type": "AzureSqlSource",
            "sqlReaderQuery": "SELECT LastExtractedValue FROM dbo.ETL_Watermark WHERE TableName = 'Report'"
          },
          "dataset": { "referenceName": "DS_Sql_Operations", "type": "DatasetReference" }
        }
      },
      {
        "name": "Lookup_New_Watermark",
        "type": "Lookup",
        "typeProperties": {
          "source": {
            "type": "AzureSqlSource",
            "sqlReaderQuery": "SELECT ISNULL(MAX(updatedAt), '1900-01-01') AS NewWatermark FROM dbo.Report"
          },
          "dataset": { "referenceName": "DS_Sql_Operations", "type": "DatasetReference" }
        }
      },
      {
        "name": "Copy_Incremental_Reports",
        "type": "Copy",
        "dependsOn": [
          { "activity": "Lookup_Old_Watermark", "dependencyConditions": ["Succeeded"] },
          { "activity": "Lookup_New_Watermark", "dependencyConditions": ["Succeeded"] }
        ],
        "typeProperties": {
          "source": {
            "type": "AzureSqlSource",
            "sqlReaderQuery": "SELECT r.reportId, r.title, r.descriptionText, r.locationRaw, r.status, r.categoryId, r.aiConfidence, r.createdAt, r.updatedAt, r.userId, u.role AS userRole, u.isAnonymous, COUNT(a.attachmentId) AS attachmentCount, r.transcribedVoiceText FROM dbo.Report r LEFT JOIN dbo.[User] u ON r.userId = u.userId LEFT JOIN dbo.Attachment a ON r.reportId = a.reportId WHERE r.updatedAt > '@{activity('Lookup_Old_Watermark').output.firstRow.LastExtractedValue}' AND r.updatedAt <= '@{activity('Lookup_New_Watermark').output.firstRow.NewWatermark}' GROUP BY r.reportId, r.title, r.descriptionText, r.locationRaw, r.status, r.categoryId, r.aiConfidence, r.createdAt, r.updatedAt, r.userId, u.role, u.isAnonymous, r.transcribedVoiceText"
          },
          "sink": {
            "type": "AzureSqlSink",
            "writeBehavior": "upsert",
            "upsertSettings": {
              "useTempDB": true,
              "interimSchemaName": "hot",
              "keyColumnNames": ["reportId"]
            }
          }
        }
      },
      {
        "name": "Update_Watermark",
        "type": "SqlServerStoredProcedure",
        "dependsOn": [
          { "activity": "Copy_Incremental_Reports", "dependencyConditions": ["Succeeded"] }
        ],
        "typeProperties": {
          "storedProcedureName": "[dbo].[sp_UpdateWatermark]",
          "storedProcedureParameters": {
            "TableName": { "value": "Report", "type": "String" },
            "NewWatermarkValue": { "value": "@{activity('Lookup_New_Watermark').output.firstRow.NewWatermark}", "type": "DateTime" }
          }
        }
      }
    ]
  }
}
```

### C.2 Pipeline Execution Trigger Manifest

```json
{
  "name": "Trigger_Sync_15Min",
  "properties": {
    "type": "ScheduleTrigger",
    "typeProperties": {
      "recurrence": {
        "frequency": "Minute",
        "interval": 15,
        "startTime": "2026-04-01T00:00:00Z",
        "timeZone": "UTC"
      }
    },
    "pipelines": [
      {
        "pipelineReference": {
          "type": "PipelineReference",
          "referenceName": "PL_Sync_Operations_To_Analytics"
        }
      }
    ]
  }
}
```

---

## APPENDIX D: Artificial Intelligence Subsystem Specs & Code

### D.1 OpenAI Whisper Speech Recognition Conditioning Code

The voice processing endpoint (`app/routers/voice.py`) initializes OpenAI Whisper `turbo` locally and uses Egyptian Arabic prompt injection to ensure dialect accuracy.

```python
import os
import shutil
import tempfile
import whisper
from fastapi import APIRouter, File, UploadFile, HTTPException, Depends

router = APIRouter(prefix="/api/v1/voice", tags=["AI Voice"])

# Global Singleton Loader for OpenAI Whisper Model
_whisper_model = None

def get_whisper_model():
    global _whisper_model
    if _whisper_model is None:
        # Load local whisper model (turbo)
        _whisper_model = whisper.load_model("turbo")
    return _whisper_model

@router.post("/transcribe")
async def transcribe_audio(
    file: UploadFile = File(...),
    model: whisper.Whisper = Depends(get_whisper_model)
):
    """
    Transcribe Egyptian Arabic voice report descriptions.
    Uses prompt-tuned Whisper to handle Egyptian colloquialisms.
    """
    allowed_extensions = {".wav", ".mp3", ".m4a", ".ogg", ".flac"}
    ext = os.path.splitext(file.filename)[1].lower()
    if ext not in allowed_extensions:
        raise HTTPException(status_code=400, detail="Unsupported audio format")

    with tempfile.NamedTemporaryFile(delete=False, suffix=ext) as temp_audio:
        shutil.copyfileobj(file.file, temp_audio)
        temp_path = temp_audio.name

    try:
        # Egyptian Arabic Prompt Conditioning
        dialect_prompt = (
            "يا باشا، إحنا هنا بنتكلم مصري عادي، وبنقول كلام زي 'إزيك' "
            "و'عملت إيه' و'شغل الموتور'. ركز مع اللهجة المصرية."
        )
      
        result = model.transcribe(
            temp_path,
            language="ar",
            initial_prompt=dialect_prompt,
            fp16=False
        )
      
        return {
            "filename": file.filename,
            "transcription": result.get("text", "").strip(),
            "language": result.get("language", "ar")
        }
    finally:
        if os.path.exists(temp_path):
            os.remove(temp_path)
```

---

### D.2 Retrieval-Augmented Generation (RAG) Legal Vector Indexing Code

```python
from langchain_community.document_loaders import PyPDFDirectoryLoader
from langchain_text_splitters import RecursiveCharacterTextSplitter
from langchain_community.embeddings import HuggingFaceEmbeddings
from langchain_community.vectorstores import FAISS
import os

class LegalRAGPipeline:
    def __init__(self, pdf_dir: str, index_save_path: str):
        self.pdf_dir = pdf_dir
        self.index_save_path = index_save_path
        self.embeddings = HuggingFaceEmbeddings(
            model_name="sentence-transformers/paraphrase-multilingual-MiniLM-L12-v2"
        )

    def build_or_load_index(self):
        if os.path.exists(self.index_save_path):
            return FAISS.load_local(
                self.index_save_path, 
                self.embeddings, 
                allow_dangerous_deserialization=True
            )
      
        loader = PyPDFDirectoryLoader(self.pdf_dir)
        raw_documents = loader.load()
      
        # Legal Document Chunking Strategy
        text_splitter = RecursiveCharacterTextSplitter(
            chunk_size=1000,
            chunk_overlap=200,
            separators=["\n\n", "\n", "المادة", "البند", " "]
        )
        chunks = text_splitter.split_documents(raw_documents)
      
        vectorstore = FAISS.from_documents(chunks, self.embeddings)
        vectorstore.save_local(self.index_save_path)
        return vectorstore
```

---

### D.3 Cryptographic Identity Protection (SHA-256 Hashing Logic)

```python
import hashlib
import os

SYSTEM_SALT = os.getenv("NATIONAL_ID_SALT", "MoI_Egypt_Secure_Salt_2026_v1")

def hash_national_id(national_id: str) -> str:
    """
    Computes deterministic salted SHA-256 hash of Egyptian National ID.
    Enables indexed database matching without storing PII.
    """
    clean_id = national_id.strip()
    salted_string = f"{clean_id}{SYSTEM_SALT}".encode("utf-8")
    return hashlib.sha256(salted_string).hexdigest()
```

---

## APPENDIX E: Master Configuration & Deployment Infrastructure

### E.1 Environment Variables Template (`.env.example`)

```env
# =========================================================================
# MOI DIGITAL REPORTING SYSTEM - MASTER ENVIRONMENT CONFIGURATION
# =========================================================================

# App Execution Profile
ENVIRONMENT=production
DEBUG=False
PORT=8000

# Security & Key Vault
SECRET_KEY=9a8b7c6d5e4f3a2b1c0d9e8f7a6b5c4d3e2f1a0b
NATIONAL_ID_SALT=MoI_Egypt_Secure_Salt_2026_v1
AZURE_KEY_VAULT_NAME=moi-reporting-kv

# Database Connection Strings (Azure SQL)
SQL_SERVER=moi-sql-server.database.windows.net
OPS_DB_NAME=MoI_Reporting_Ops_DB
ANALYTICS_DB_NAME=MoI_Reporting_Analytics_DB
DB_USERNAME=moi_admin
DB_PASSWORD=SecurePassword2026!
DATABASE_URL=mssql+pyodbc://moi_admin:SecurePassword2026!@moi-sql-server.database.windows.net/MoI_Reporting_Ops_DB?driver=ODBC+Driver+18+for+SQL+Server

# Azure Blob Storage Configuration
AZURE_STORAGE_CONNECTION_STRING=DefaultEndpointsProtocol=https;AccountName=moistorage;AccountKey=...;EndpointSuffix=core.windows.net
BLOB_CONTAINER_NAME=evidence-attachments

# AI Subsystem Paths
WHISPER_MODEL_SIZE=turbo
RAG_LAW_BOOKS_DIR=RAG_pipeline/All_Law_Books
FAISS_INDEX_PATH=RAG_pipeline/faiss_index
```

### E.2 Backend Container Dockerfile Manifest

```dockerfile
FROM python:3.11-slim

# Install system dependencies, MS ODBC Driver 18, and ffmpeg
RUN apt-get update && apt-get install -y --no-install-recommends \
    curl \
    gnupg2 \
    unixodbc-dev \
    ffmpeg \
    build-essential \
    && curl https://packages.microsoft.com/keys/microsoft.asc | apt-key add - \
    && curl https://packages.microsoft.com/config/debian/11/prod.list > /etc/apt/sources.list.d/mssql-release.list \
    && apt-get update \
    && ACCEPT_EULA=Y apt-get install -y msodbcsql18 \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY . .

EXPOSE 8000

CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000"]
```

---

*End of Appendix*
