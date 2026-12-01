-- ============================================================================
-- 山姆代购 / 回老家带货拼单系统 - PostgreSQL 建表脚本
-- 适用环境：腾讯云开发 CloudBase (PG 模式) htyunkaifai-d1gx3gwv639ded757
-- 说明：所有表统一带 sam_ 前缀，与现有酒店看板/工作台表完全隔离
-- ============================================================================

-- 1. 系统配置表（单行 id = 1：管理口令哈希、收款码、展示模式、默认跑腿费档位）
CREATE TABLE IF NOT EXISTS sam_config (
  id INTEGER PRIMARY KEY DEFAULT 1 CHECK (id = 1),
  shop_title TEXT NOT NULL DEFAULT '北京山姆顺路带货',
  -- 默认初始管理口令为 sam2026 的 SHA-256 哈希，上线后请立即在管理端「系统设置」修改
  admin_password_hash TEXT NOT NULL DEFAULT '6bf702d10e9743e2937ea4da6881111b90e4d231da21c25c504eb119a8fede20',
  pay_qr_image TEXT NOT NULL DEFAULT '',
  -- 'split' = 明码标价（原价 + 跑腿费明细） | 'combined' = 含费一口价
  price_display_mode TEXT NOT NULL DEFAULT 'split',
  fee_tiers JSONB NOT NULL DEFAULT '{"small": 3, "medium": 5, "large": 10}'::jsonb,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 2. 采购批次表（总开关 + 定时自动截单 + 推车拿货勾选持久化）
CREATE TABLE IF NOT EXISTS sam_batches (
  id SERIAL PRIMARY KEY,
  title TEXT NOT NULL,
  -- 'open' = 接单中 | 'closed' = 已截单
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'closed')),
  notice TEXT NOT NULL DEFAULT '',
  deadline_at TIMESTAMPTZ,
  -- 记录超市推车视图的拿货勾选状态：{ "product_id": true/false }
  picked_map JSONB NOT NULL DEFAULT '{}'::jsonb,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 3. 商品表（原价 + 跑腿费档位/自定义 + 标签 + 上下架）
CREATE TABLE IF NOT EXISTS sam_products (
  id SERIAL PRIMARY KEY,
  name TEXT NOT NULL,
  category TEXT NOT NULL DEFAULT '烘焙',
  spec TEXT NOT NULL DEFAULT '',
  cost_price NUMERIC(10, 2) NOT NULL DEFAULT 0,
  -- 'small' | 'medium' | 'large' | 'custom'
  fee_tier TEXT NOT NULL DEFAULT 'small',
  service_fee NUMERIC(10, 2) NOT NULL DEFAULT 3,
  image_url TEXT NOT NULL DEFAULT '',
  tags JSONB NOT NULL DEFAULT '[]'::jsonb,
  is_active BOOLEAN NOT NULL DEFAULT true,
  sort_order INTEGER NOT NULL DEFAULT 0,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 4. 订单表（锁死下单快照 + 精确应付总额 + 缺货应退 + 结账状态）
CREATE TABLE IF NOT EXISTS sam_orders (
  id SERIAL PRIMARY KEY,
  batch_id INTEGER NOT NULL REFERENCES sam_batches(id) ON DELETE CASCADE,
  client_id TEXT NOT NULL DEFAULT '',
  buyer_name TEXT NOT NULL,
  buyer_phone TEXT NOT NULL DEFAULT '',
  -- 快照数组：[{product_id, name, spec, cost_price, fee_tier, service_fee, qty, purchased_qty}]
  items JSONB NOT NULL DEFAULT '[]'::jsonb,
  wish_note TEXT NOT NULL DEFAULT '',
  goods_total NUMERIC(10, 2) NOT NULL DEFAULT 0,
  fee_total NUMERIC(10, 2) NOT NULL DEFAULT 0,
  total_amount NUMERIC(10, 2) NOT NULL DEFAULT 0,
  refund_amount NUMERIC(10, 2) NOT NULL DEFAULT 0,
  is_settled BOOLEAN NOT NULL DEFAULT false,
  admin_note TEXT NOT NULL DEFAULT '',
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 常用查询索引
CREATE INDEX IF NOT EXISTS idx_sam_orders_batch_id ON sam_orders (batch_id);
CREATE INDEX IF NOT EXISTS idx_sam_orders_client_id ON sam_orders (client_id);
CREATE INDEX IF NOT EXISTS idx_sam_products_active_sort ON sam_products (is_active, sort_order, id);

-- ============================================================================
-- 5. 数据库层硬拦截触发器：截单后彻底禁止新增或篡改订单（允许管理端核销/标记缺货退款）
-- ============================================================================
CREATE OR REPLACE FUNCTION sam_guard_order_write()
RETURNS TRIGGER AS $$
DECLARE
  v_status TEXT;
  v_deadline TIMESTAMPTZ;
BEGIN
  SELECT status, deadline_at
    INTO v_status, v_deadline
    FROM sam_batches
   WHERE id = NEW.batch_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION '批次不存在';
  END IF;

  -- 新增订单：必须处于 open 状态且未超过自动截单时间
  IF TG_OP = 'INSERT' THEN
    IF v_status <> 'open' OR (v_deadline IS NOT NULL AND now() > v_deadline) THEN
      RAISE EXCEPTION '本轮已截单，无法提交新订单';
    END IF;
    NEW.updated_at := now();
    RETURN NEW;
  END IF;

  -- 更新订单：截单后禁止修改买家信息、许愿备注、锁定金额，但允许管理端核销收款/记录缺货退款
  IF TG_OP = 'UPDATE' THEN
    IF v_status <> 'open' OR (v_deadline IS NOT NULL AND now() > v_deadline) THEN
      IF NEW.batch_id IS DISTINCT FROM OLD.batch_id
         OR NEW.buyer_name IS DISTINCT FROM OLD.buyer_name
         OR NEW.buyer_phone IS DISTINCT FROM OLD.buyer_phone
         OR NEW.wish_note IS DISTINCT FROM OLD.wish_note
         OR NEW.goods_total IS DISTINCT FROM OLD.goods_total
         OR NEW.fee_total IS DISTINCT FROM OLD.fee_total
         OR NEW.total_amount IS DISTINCT FROM OLD.total_amount THEN
        RAISE EXCEPTION '本轮已截单，订单内容已锁定，无法修改';
      END IF;
    END IF;
    NEW.updated_at := now();
    RETURN NEW;
  END IF;

  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_sam_guard_order_write ON sam_orders;
CREATE TRIGGER trg_sam_guard_order_write
  BEFORE INSERT OR UPDATE ON sam_orders
  FOR EACH ROW
  EXECUTE FUNCTION sam_guard_order_write();

-- ============================================================================
-- 6. CloudBase PostgREST 匿名访问权限（遵循 CloudBase 无服务器 H5 搭建手册）
-- ============================================================================
ALTER TABLE sam_config DISABLE ROW LEVEL SECURITY;
ALTER TABLE sam_batches DISABLE ROW LEVEL SECURITY;
ALTER TABLE sam_products DISABLE ROW LEVEL SECURITY;
ALTER TABLE sam_orders DISABLE ROW LEVEL SECURITY;

GRANT SELECT, INSERT, UPDATE, DELETE ON sam_config TO anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON sam_batches TO anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON sam_products TO anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON sam_orders TO anon, authenticated;

GRANT USAGE, SELECT ON SEQUENCE sam_batches_id_seq TO anon, authenticated;
GRANT USAGE, SELECT ON SEQUENCE sam_products_id_seq TO anon, authenticated;
GRANT USAGE, SELECT ON SEQUENCE sam_orders_id_seq TO anon, authenticated;

-- ============================================================================
-- 7. 初始化默认配置、示例批次与示例商品（可直接在管理端修改或删除）
-- ============================================================================
INSERT INTO sam_config (id) VALUES (1) ON CONFLICT (id) DO NOTHING;

INSERT INTO sam_batches (title, status, notice)
SELECT '示例批次 · 周末回老家顺路带货', 'open', '仅带包装好的标品，下单后长按收款码按总额转账，截单后锁定清单。'
WHERE NOT EXISTS (SELECT 1 FROM sam_batches);

INSERT INTO sam_products (name, category, spec, cost_price, fee_tier, service_fee, tags, sort_order)
SELECT * FROM (VALUES
  ('Member''s Mark 原味伯爵瑞士卷', '烘焙', '16片/盒 1.2kg', 59.80, 'medium', 5.00, '["冷链","热销"]'::jsonb, 10),
  ('Member''s Mark 牛肉卷 / 烤鸡（包装款）', '零食', '标准装', 39.80, 'small', 3.00, '["热销"]'::jsonb, 20),
  ('Member''s Mark 鲜牛奶 / 整箱饮品', '酒水饮料', '大箱装', 68.00, 'large', 10.00, '["重物"]'::jsonb, 30)
) AS v(name, category, spec, cost_price, fee_tier, service_fee, tags, sort_order)
WHERE NOT EXISTS (SELECT 1 FROM sam_products);
