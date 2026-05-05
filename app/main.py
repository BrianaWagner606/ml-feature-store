from fastapi import FastAPI

from app.routers.features import router as features_router

app = FastAPI(
    title="ML Feature Store API",
    description="Unified REST API for SageMaker Feature Store — online + offline retrieval",
    version="1.0.0",
)

app.include_router(features_router)


@app.get("/health")
def health():
    return {"status": "healthy"}
