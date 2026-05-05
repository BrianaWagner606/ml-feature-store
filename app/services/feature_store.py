"""
SageMaker Feature Store client wrapper.
Provides unified online (real-time) and offline (batch) retrieval.
"""

import os
from typing import Any

import boto3

REGION      = os.environ.get("AWS_REGION", "us-east-1")
ENVIRONMENT = os.environ.get("ENVIRONMENT", "dev")

FEATURE_GROUPS = {
    "customer-profile":  f"customer-profile-{ENVIRONMENT}",
    "customer-activity": f"customer-activity-{ENVIRONMENT}",
}

_featurestore_client = None


def _client():
    global _featurestore_client
    if _featurestore_client is None:
        _featurestore_client = boto3.client("sagemaker-featurestore-runtime", region_name=REGION)
    return _featurestore_client


def get_online_features(entity_id: str, group_names: list[str] | None = None) -> dict[str, Any]:
    """
    Retrieve online features for a single entity across one or more feature groups.
    Returns a merged dict of feature_name → value.
    """
    if group_names is None:
        group_names = list(FEATURE_GROUPS.keys())

    result: dict[str, Any] = {"entity_id": entity_id, "feature_groups": {}}
    for alias in group_names:
        fg_name = FEATURE_GROUPS.get(alias)
        if not fg_name:
            continue
        try:
            resp = _client().get_record(
                FeatureGroupName=fg_name,
                RecordIdentifierValueAsString=entity_id,
            )
            record = resp.get("Record", [])
            features = {f["FeatureName"]: f["ValueAsString"] for f in record}
            result["feature_groups"][alias] = features
        except _client().exceptions.ResourceNotFoundException:
            result["feature_groups"][alias] = {}

    return result


def batch_get_online_features(entity_ids: list[str], group_names: list[str] | None = None) -> list[dict]:
    """
    Batch retrieve online features for multiple entities.
    Uses BatchGetRecord for efficiency (up to 100 records per call).
    """
    if group_names is None:
        group_names = list(FEATURE_GROUPS.keys())

    identifiers = [
        {
            "FeatureGroupName": FEATURE_GROUPS[alias],
            "RecordIdentifiersValueAsString": entity_ids,
        }
        for alias in group_names
        if alias in FEATURE_GROUPS
    ]

    resp = _client().batch_get_record(Identifiers=identifiers)

    # Build entity → merged features dict
    merged: dict[str, dict] = {eid: {"entity_id": eid} for eid in entity_ids}
    for r in resp.get("Records", []):
        eid = next((f["ValueAsString"] for f in r["Record"] if f["FeatureName"] in ("customer_id",)), None)
        if eid and eid in merged:
            for f in r["Record"]:
                merged[eid][f["FeatureName"]] = f["ValueAsString"]

    return list(merged.values())


def list_feature_groups() -> list[dict]:
    sm = boto3.client("sagemaker", region_name=REGION)
    groups = []
    paginator = sm.get_paginator("list_feature_groups")
    for page in paginator.paginate(FeatureGroupStatusEquals="Created"):
        for fg in page.get("FeatureGroupSummaries", []):
            groups.append({
                "name":             fg["FeatureGroupName"],
                "status":           fg["FeatureGroupStatus"],
                "creation_time":    str(fg.get("CreationTime", "")),
                "offline_enabled":  fg.get("OfflineStoreStatus", {}).get("Status") == "Active",
                "online_enabled":   fg.get("OnlineStoreStatus", {}).get("Status") == "Active",
            })
    return groups
