-- ============================================================================
-- 已收款订单保护：已标记「已收款」的订单，既不能移入回收站，也不能被物理删除
-- 目的：防止误删导致对账断链。需要清理时，先取消「已收款」标记再删。
-- ============================================================================

CREATE OR REPLACE FUNCTION sam_block_settled_order_loss()
RETURNS TRIGGER AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    IF OLD.is_settled THEN
      RAISE EXCEPTION '已收款订单不允许删除（订单 #%，金额 %）：请先取消「已收款」标记', OLD.id, OLD.total_amount;
    END IF;
    RETURN OLD;
  END IF;

  IF TG_OP = 'UPDATE' THEN
    -- 只拦「从正常进入回收站」这一种动作，恢复动作不受影响
    IF NEW.is_deleted AND NOT OLD.is_deleted AND OLD.is_settled THEN
      RAISE EXCEPTION '已收款订单不允许移入回收站（订单 #%）：请先取消「已收款」标记', OLD.id;
    END IF;
    RETURN NEW;
  END IF;

  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_sam_block_settled_loss ON sam_orders;
CREATE TRIGGER trg_sam_block_settled_loss
  BEFORE UPDATE OR DELETE ON sam_orders
  FOR EACH ROW
  EXECUTE FUNCTION sam_block_settled_order_loss();
