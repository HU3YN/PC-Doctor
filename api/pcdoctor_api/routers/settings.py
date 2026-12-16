"""The master's settings kept in the database: for now, the shop's details
printed on a customer service report."""

from __future__ import annotations

from typing import Annotated

from fastapi import APIRouter, Depends
from sqlalchemy.orm import Session

from ..db import get_db
from ..deps import require_master
from ..models import Setting
from ..schemas import ShopSettings

router = APIRouter(
    prefix="/api/settings", tags=["settings"], dependencies=[Depends(require_master)]
)

Db = Annotated[Session, Depends(get_db)]

SHOP = "shop"


@router.get("/shop", response_model=ShopSettings)
def read_shop(db: Db) -> ShopSettings:
    row = db.get(Setting, SHOP)
    if row is None or not isinstance(row.value, dict):
        return ShopSettings()
    # Read field by field: a value stored by an older version that no longer
    # passes the checks is dropped instead of breaking the report.
    known = {k: v for k, v in row.value.items() if k in ShopSettings.model_fields}
    try:
        return ShopSettings.model_validate(known)
    except ValueError:
        return ShopSettings()


@router.put("/shop", response_model=ShopSettings)
def save_shop(fields: ShopSettings, db: Db) -> ShopSettings:
    row = db.get(Setting, SHOP)
    if row is None:
        row = Setting(key=SHOP)
        db.add(row)
    row.value = fields.model_dump()
    db.commit()
    return fields
