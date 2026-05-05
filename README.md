# ML Feature Store

A production-grade ML Feature Store on AWS. Glue ETL jobs transform raw events into features that are written to both the SageMaker Feature Store offline store (S3 / Glue catalog) and the online store (sub-millisecond DynamoDB-backed lookups). A FastAPI feature server exposes a unified REST API for training data retrieval and real-time feature serving.

## Architecture

```
Raw Data Sources
  (S3 / Kinesis)
        │
        ▼
  AWS Glue ETL
   (Python shell)
        │
        ├──► SageMaker Feature Store
        │         ├── Offline Store  → S3 + Glue Catalog
        │         │      (historical training data,
        │         │       Athena queryable)
        │         │
        │         └── Online Store   → DynamoDB-backed
        │                (< 10ms reads, real-time serving)
        │
        ▼
  Feature Server (FastAPI on ECS Fargate)
        ├── GET  /features/{entity_id}          — real-time serving
        ├── POST /features/batch                — batch retrieval
        ├── GET  /feature-groups                — list feature groups
        └── POST /ingest                        — manual ingest
```

## Feature Groups

| Feature Group | Entity | Features |
|---|---|---|
| `customer-profile` | customer_id | tenure, contract_type, monthly_charges, total_charges, num_products |
| `customer-activity` | customer_id | logins_30d, support_tickets_30d, page_views_7d, last_active_days |
| `transaction-summary` | customer_id | tx_count_30d, avg_tx_amount, total_spend_30d, churn_risk_score |

## Stack

| Layer | Service |
|---|---|
| ETL / Transformation | AWS Glue (Python shell) |
| Feature Storage | Amazon SageMaker Feature Store |
| Offline Store | Amazon S3 + AWS Glue Catalog |
| Query Engine | Amazon Athena |
| Feature API | FastAPI on Amazon ECS Fargate |
| Container Registry | Amazon ECR |
| Infrastructure | Terraform |

## Project Structure

```
ml-feature-store/
├── glue/
│   ├── customer_profile_etl.py     # Glue job: raw → customer-profile features
│   └── customer_activity_etl.py    # Glue job: raw → activity features
├── app/
│   ├── main.py                     # FastAPI application
│   ├── routers/
│   │   └── features.py             # Feature serving endpoints
│   └── services/
│       └── feature_store.py        # SageMaker FeatureStore client wrapper
├── Dockerfile
├── requirements.txt
├── terraform/
│   ├── providers.tf
│   ├── variables.tf
│   ├── main.tf                     # S3, IAM, ECR, ECS, ALB, Glue, Athena
│   └── outputs.tf
└── README.md
```

## Deployment

### 1. Provision infrastructure

```bash
cd terraform/
terraform init
terraform apply
```

### 2. Build & push the feature server

```bash
ECR=$(terraform output -raw ecr_url)
aws ecr get-login-password | docker login --username AWS --password-stdin $ECR
docker build -t ml-feature-store .
docker tag ml-feature-store:latest $ECR:latest
docker push $ECR:latest
```

### 3. Run a Glue ETL job

```bash
# Upload raw data first
BUCKET=$(terraform output -raw data_bucket)
aws s3 cp data/customers.csv s3://$BUCKET/raw/customers/

# Trigger the Glue job
aws glue start-job-run --job-name $(terraform output -raw glue_profile_job)
```

### 4. Query features via the API

```bash
ALB=$(terraform output -raw alb_dns_name)

# Real-time single entity
curl http://$ALB/features/customer_123

# Batch retrieval
curl -X POST http://$ALB/features/batch \
  -H "Content-Type: application/json" \
  -d '{"entity_ids": ["customer_123", "customer_456"], "feature_groups": ["customer-profile"]}'
```

### 5. Query offline store with Athena

```bash
aws athena start-query-execution \
  --query-string "SELECT * FROM sagemaker_featurestore.customer_profile_dev LIMIT 10" \
  --result-configuration OutputLocation=s3://$(terraform output -raw data_bucket)/athena-results/
```

## Architecture Decisions

- **Online + offline duality:** The SageMaker Feature Store online store gives sub-10ms feature retrieval for real-time inference, while the offline store provides the full historical dataset for training — no custom sync logic needed.
- **Glue Python shell over Spark:** For feature computation on tabular CSVs at moderate scale (< 50M rows), Glue Python shell jobs (pandas/awswrangler) start in ~15s vs. 5–10 minutes for Spark, reducing ETL latency significantly.
- **Unified API layer:** The FastAPI feature server abstracts over the Feature Store SDK, making it easy to switch between online and offline retrieval and to add access control / audit logging in a single place.
