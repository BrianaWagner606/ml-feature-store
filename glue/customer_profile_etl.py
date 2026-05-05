"""
Glue Python shell job: raw customer CSV → customer-profile feature group.

Reads from s3://<bucket>/raw/customers/<date>/
Computes derived features (tenure buckets, normalized charges, etc.)
Ingests into SageMaker Feature Store (online + offline).
"""

import os
import sys
from datetime import datetime, timezone

import awswrangler as wr
import boto3
import pandas as pd
import sagemaker
from sagemaker.feature_store.feature_group import FeatureGroup
from sagemaker.session import Session

BUCKET            = os.environ["BUCKET"]
REGION            = os.environ.get("AWS_REGION", "us-east-1")
ENVIRONMENT       = os.environ.get("ENVIRONMENT", "dev")
FEATURE_GROUP     = f"customer-profile-{ENVIRONMENT}"
INPUT_PREFIX      = os.environ.get("INPUT_PREFIX", "raw/customers/")

boto_session   = boto3.Session(region_name=REGION)
sm_client      = boto_session.client("sagemaker")
sm_session     = Session(boto_session=boto_session, sagemaker_client=sm_client)
feature_group  = FeatureGroup(name=FEATURE_GROUP, sagemaker_session=sm_session)


def compute_features(df: pd.DataFrame) -> pd.DataFrame:
    out = pd.DataFrame()
    out["customer_id"]       = df["CustomerID"].astype(str)
    out["tenure"]            = df["tenure"].fillna(0).astype(float)
    out["contract_type"]     = df["Contract"].map({"Month-to-month": 0, "One year": 1, "Two year": 2}).fillna(0).astype(float)
    out["monthly_charges"]   = df["MonthlyCharges"].fillna(0.0).astype(float)
    out["total_charges"]     = pd.to_numeric(df["TotalCharges"], errors="coerce").fillna(0.0).astype(float)
    out["num_products"]      = df.filter(like="Service").apply(lambda col: (col == "Yes").astype(int)).sum(axis=1).astype(float)
    out["event_time"]        = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    return out


def run():
    print(f"Reading raw data from s3://{BUCKET}/{INPUT_PREFIX}")
    df_raw = wr.s3.read_csv(path=f"s3://{BUCKET}/{INPUT_PREFIX}")
    print(f"Rows read: {len(df_raw)}")

    df_features = compute_features(df_raw)
    print(f"Features computed: {df_features.shape}")

    print(f"Ingesting to feature group: {FEATURE_GROUP}")
    feature_group.ingest(data_frame=df_features, max_workers=4, wait=True)
    print("Ingest complete.")


if __name__ == "__main__":
    run()
