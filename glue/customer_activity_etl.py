"""
Glue Python shell job: raw event logs → customer-activity feature group.

Reads daily clickstream / support events from S3,
aggregates into 7d and 30d windows,
ingests into SageMaker Feature Store.
"""

import os
from datetime import datetime, timezone

import awswrangler as wr
import boto3
import pandas as pd
import sagemaker
from sagemaker.feature_store.feature_group import FeatureGroup
from sagemaker.session import Session

BUCKET         = os.environ["BUCKET"]
REGION         = os.environ.get("AWS_REGION", "us-east-1")
ENVIRONMENT    = os.environ.get("ENVIRONMENT", "dev")
FEATURE_GROUP  = f"customer-activity-{ENVIRONMENT}"
INPUT_PREFIX   = os.environ.get("INPUT_PREFIX", "raw/events/")

boto_session   = boto3.Session(region_name=REGION)
sm_client      = boto_session.client("sagemaker")
sm_session     = Session(boto_session=boto_session, sagemaker_client=sm_client)
feature_group  = FeatureGroup(name=FEATURE_GROUP, sagemaker_session=sm_session)


def compute_features(df: pd.DataFrame) -> pd.DataFrame:
    """
    Expects columns: customer_id, event_type, timestamp
    event_type: login | support_ticket | page_view
    """
    df["timestamp"] = pd.to_datetime(df["timestamp"], utc=True)
    now = datetime.now(timezone.utc)

    def window_count(grp, event_type, days):
        cutoff = now - pd.Timedelta(days=days)
        mask = (grp["event_type"] == event_type) & (grp["timestamp"] >= cutoff)
        return mask.sum()

    def days_since_last(grp):
        if grp.empty:
            return 999.0
        return (now - grp["timestamp"].max()).days

    features = []
    for cid, grp in df.groupby("customer_id"):
        features.append({
            "customer_id":          str(cid),
            "logins_30d":           float(window_count(grp, "login", 30)),
            "support_tickets_30d":  float(window_count(grp, "support_ticket", 30)),
            "page_views_7d":        float(window_count(grp, "page_view", 7)),
            "last_active_days":     float(days_since_last(grp)),
            "event_time":           now.strftime("%Y-%m-%dT%H:%M:%SZ"),
        })

    return pd.DataFrame(features)


def run():
    print(f"Reading event data from s3://{BUCKET}/{INPUT_PREFIX}")
    df_raw = wr.s3.read_csv(path=f"s3://{BUCKET}/{INPUT_PREFIX}")
    print(f"Rows read: {len(df_raw)}")

    df_features = compute_features(df_raw)
    print(f"Features computed for {len(df_features)} entities")

    print(f"Ingesting to feature group: {FEATURE_GROUP}")
    feature_group.ingest(data_frame=df_features, max_workers=4, wait=True)
    print("Ingest complete.")


if __name__ == "__main__":
    run()
