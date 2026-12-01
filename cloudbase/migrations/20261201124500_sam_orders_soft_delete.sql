-- ============================================================================
-- 订单软删除：删除只打标记，保留全部付款与商品记录，可随时从回收站恢复
-- ============================================================================

ALTER TABLE sam_orders
  ADD COLUMN IF NOT EXISTS is_deleted BOOLEAN NOT NULL DEFAULT false;

-- 软删除时间与操作来源（便于事后追溯是谁在什么时候删的）
ALTER TABLE sam_orders
  ADD COLUMN IF NOT EXISTS deleted_at TIMESTAMPTZ;

CREATE INDEX IF NOT EXISTS idx_sam_orders_deleted
  ON sam_orders (batch_id, is_deleted);

COMMENT ON COLUMN sam_orders.is_deleted IS '软删除标记：true 表示已进回收站，前端默认不显示，数据仍保留';
COMMENT ON COLUMN sam_orders.deleted_at IS '进入回收站的时间';
