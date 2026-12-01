-- ============================================================================
-- 商品多图：images 存图组（第一张为首图），image_url 继续作为首图，保持导出/打印兼容
-- ============================================================================

ALTER TABLE sam_products
  ADD COLUMN IF NOT EXISTS images JSONB NOT NULL DEFAULT '[]'::jsonb;

ALTER TABLE sam_products
  ADD COLUMN IF NOT EXISTS image_count INTEGER NOT NULL DEFAULT 0;

-- 回填：原来单张图写进 images，并记数量
UPDATE sam_products
   SET images = jsonb_build_array(image_url),
       image_count = 1
 WHERE coalesce(image_url, '') <> ''
   AND jsonb_array_length(images) = 0;

UPDATE sam_products
   SET image_count = jsonb_array_length(images)
 WHERE jsonb_array_length(images) > 0
   AND image_count <> jsonb_array_length(images);

COMMENT ON COLUMN sam_products.images IS '商品图组，JSON 字符串数组，第一张为首图';
COMMENT ON COLUMN sam_products.image_count IS '图组数量，列表页用来显示角标，避免拉取大图';
