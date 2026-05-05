"""
Feature serving REST endpoints.
"""

from typing import List, Optional

import boto3
import sagemaker
from fastapi import APIRouter, HTTPException, Query
from pydantic import BaseModel
from sagemaker.feature_store.feature_group import FeatureGroup
from sagemaker.session import Session

from app.services.feature_store import (
    batch_get_online_features,
    get_online_features,
    list_feature_groups,
)

router = APIRouter()


class BatchRequest(BaseModel):
    entity_ids: List[str]
    feature_groups: Optional[List[str]] = None


class IngestRequest(BaseModel):
    feature_group: str
    records: List[dict]


@router.get("/features/{entity_id}", summary="Get real-time features for one entity")
async def get_features(entity_id: str, groups: Optional[List[str]] = Query(default=None)):
    result = get_online_features(entity_id, group_names=groups)
    return result


@router.post("/features/batch", summary="Batch retrieve features for multiple entities")
async def batch_features(req: BatchRequest):
    if len(req.entity_ids) > 100:
        raise HTTPException(status_code=400, detail="Maximum 100 entity IDs per batch request")
    return batch_get_online_features(req.entity_ids, group_names=req.feature_groups)


@router.get("/feature-groups", summary="List all feature groups")
async def get_feature_groups():
    return {"feature_groups": list_feature_groups()}


@router.post("/ingest", summary="Manually ingest records into a feature group")
async def ingest_features(req: IngestRequest):
    import os
    import pandas as pd

    region  = os.environ.get("AWS_REGION", "us-east-1")
    env     = os.environ.get("ENVIRONMENT", "dev")
    fg_name = f"{req.feature_group}-{env}"

    boto_sess = boto3.Session(region_name=region)
    sm_sess   = Session(boto_session=boto_sess)
    fg        = FeatureGroup(name=fg_name, sagemaker_session=sm_sess)

    df = pd.DataFrame(req.records)
    try:
        fg.ingest(data_frame=df, max_workers=4, wait=True)
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc))

    return {"ingested": len(req.records), "feature_group": fg_name}
