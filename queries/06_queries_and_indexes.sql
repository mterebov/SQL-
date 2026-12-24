-- Практика 6, Части 2 и 3. Диагностика медленных запросов (EXPLAIN ANALYZE + BUFFERS)
-- и сравнение 6 вариантов индексов на таблице booking (300 000 строк).
--
-- Запуск после генерации данных (queries/06_generate_data.sql):
--   docker compose exec -T db psql -U app -d coworking -v ON_ERROR_STOP=1 < queries/06_queries_and_indexes.sql

-- =============================================================================
-- ПОДГОТОВКА: сброс экспериментальных индексов для чистого бейслайна «ДО»
-- =============================================================================
DROP INDEX IF EXISTS
    idx_booking_period_gist,
    idx_booking_starts_brin,
    idx_booking_starts_btree,
    idx_booking_status_starts_btree,
    idx_booking_pending_starts_partial,
    idx_booking_space_starts_inc;

VACUUM ANALYZE booking;

-- Фиксация исходных индексов из schema.sql ДО оптимизации:
--   - pk_booking (B-tree на booking_id)
--   - uq_booking_code (B-tree на booking_code)
--   - idx_booking_space_id (B-tree на space_id — уже есть в schema.sql!)
--   - idx_booking_user_id (B-tree на user_id)
--   - idx_booking_checked_in_by (B-tree на checked_in_by)
--   - excl_booking_no_overlap (частичный GiST на space_id, booking_period
--     WHERE status IN ('pending', 'confirmed', 'checked_in') — не подходит
--     для запросов без фильтра по этим активным статусам!)
SELECT
    c.relname AS index_name,
    am.amname AS index_method,
    pg_size_pretty(pg_relation_size(c.oid)) AS index_size,
    pg_get_indexdef(c.oid) AS index_def
FROM pg_index i
JOIN pg_class c   ON c.oid = i.indexrelid
JOIN pg_class tbl ON tbl.oid = i.indrelid
JOIN pg_am am     ON am.oid = c.relam
WHERE tbl.relname = 'booking'
ORDER BY pg_relation_size(c.oid) DESC;

-- =============================================================================
-- ЧАСТЬ 2. БЕЙСЛАЙН «ДО» (только исходные индексы из schema.sql)
-- =============================================================================

-- Q1a: Поиск пересечений бронирований с неделей 2025-07-14 .. 2025-07-21 через оператор &&
-- Ожидается Seq Scan: excl_booking_no_overlap частичный и не покрывает completed/cancelled/expired.
EXPLAIN (ANALYZE, BUFFERS)
SELECT booking_id, booking_code, space_id, booking_period, status
FROM booking
WHERE booking_period && tstzrange('2025-07-14 00:00+00', '2025-07-21 00:00+00', '[)');

-- Q1b: Поиск по дате начала lower(booking_period) за ту же неделю (для сравнения Seq Scan / BRIN / B-tree)
EXPLAIN (ANALYZE, BUFFERS)
SELECT booking_id, booking_code, space_id, booking_period, status
FROM booking
WHERE lower(booking_period) >= '2025-07-14 00:00+00'
  AND lower(booking_period) <  '2025-07-21 00:00+00';

-- Q2: Поиск по редкому статусу 'pending' (~1% таблицы) и периоду (июль 2025)
EXPLAIN (ANALYZE, BUFFERS)
SELECT booking_id, booking_code, space_id, user_id, booking_period
FROM booking
WHERE status = 'pending'
  AND lower(booking_period) >= '2025-07-01 00:00+00'
  AND lower(booking_period) <  '2025-08-01 00:00+00';

-- Q3a: Агрегат по конкретному помещению RM-015 за июль 2025
-- Исходный idx_booking_space_id вычитывает все 3 000 строк помещения из кучи и отбрасывает ~92% фильтром по дате.
EXPLAIN (ANALYZE, BUFFERS)
SELECT space_id,
       count(*) AS bookings_cnt,
       sum(guests_count) AS total_guests
FROM booking
WHERE space_id = (SELECT space_id FROM space WHERE code = 'RM-015')
  AND lower(booking_period) >= '2025-07-01 00:00+00'
  AND lower(booking_period) <  '2025-08-01 00:00+00'
GROUP BY space_id;

-- Q3b: Сводный агрегат по ВСЕМ помещениям за июль 2025 (чистый Seq Scan по 300 000 строкам)
EXPLAIN (ANALYZE, BUFFERS)
SELECT space_id,
       count(*) AS bookings_cnt,
       sum(guests_count) AS total_guests
FROM booking
WHERE lower(booking_period) >= '2025-07-01 00:00+00'
  AND lower(booking_period) <  '2025-08-01 00:00+00'
GROUP BY space_id
ORDER BY bookings_cnt DESC;

-- =============================================================================
-- ЧАСТЬ 3. СРАВНЕНИЕ 6 ВАРИАНТОВ ИНДЕКСОВ
-- =============================================================================

-- -----------------------------------------------------------------------------
-- Индекс 1: GiST по booking_period — для нативных диапазонных операторов (&&, @>, <@)
-- -----------------------------------------------------------------------------
CREATE INDEX idx_booking_period_gist
    ON booking USING gist (booking_period);

ANALYZE booking;

EXPLAIN (ANALYZE, BUFFERS)
SELECT booking_id, booking_code, space_id, booking_period, status
FROM booking
WHERE booking_period && tstzrange('2025-07-14 00:00+00', '2025-07-21 00:00+00', '[)');

-- -----------------------------------------------------------------------------
-- Индекс 2: BRIN по lower(booking_period) (pages_per_range = 32)
-- Крошечный индекс (~24–48 КБ), эффективен благодаря хронологической укладке кучи
-- (физическая корреляция времени с номером страницы ~ 1.0).
-- Создаём ДО функционального B-tree, чтобы замерить чистый план с BRIN без перехвата.
-- -----------------------------------------------------------------------------
CREATE INDEX idx_booking_starts_brin
    ON booking USING brin (lower(booking_period))
    WITH (pages_per_range = 32);

ANALYZE booking;

-- Проверка физической корреляции lower(booking_period) со страницами кучи
SELECT
    round(
        corr(
            extract(epoch FROM lower(booking_period)),
            split_part(btrim(ctid::text, '()'), ',', 1)::double precision
        )::numeric,
        4
    ) AS physical_time_page_corr,
    pg_size_pretty(pg_relation_size('idx_booking_starts_brin')) AS brin_size
FROM booking;

-- Q1b через BRIN (неделя)
EXPLAIN (ANALYZE, BUFFERS)
SELECT booking_id, booking_code, space_id, booking_period, status
FROM booking
WHERE lower(booking_period) >= '2025-07-14 00:00+00'
  AND lower(booking_period) <  '2025-07-21 00:00+00';

-- Q3b через BRIN (месяц по всем помещениям)
EXPLAIN (ANALYZE, BUFFERS)
SELECT space_id,
       count(*) AS bookings_cnt,
       sum(guests_count) AS total_guests
FROM booking
WHERE lower(booking_period) >= '2025-07-01 00:00+00'
  AND lower(booking_period) <  '2025-08-01 00:00+00'
GROUP BY space_id
ORDER BY bookings_cnt DESC;

-- -----------------------------------------------------------------------------
-- Индекс 3: Функциональный B-tree по lower(booking_period)
-- Временно убираем BRIN для честного изолированного замера B-tree (вернём в конце).
-- -----------------------------------------------------------------------------
DROP INDEX idx_booking_starts_brin;

CREATE INDEX idx_booking_starts_btree
    ON booking (lower(booking_period));

ANALYZE booking;

-- Проверка статистики планировщика по выражению функционального индекса
SELECT tablename, attname, correlation
FROM pg_stats
WHERE tablename = 'idx_booking_starts_btree';

-- Q1b через функциональный B-tree
EXPLAIN (ANALYZE, BUFFERS)
SELECT booking_id, booking_code, space_id, booking_period, status
FROM booking
WHERE lower(booking_period) >= '2025-07-14 00:00+00'
  AND lower(booking_period) <  '2025-07-21 00:00+00';

-- Q2 через один функциональный B-tree (вычитывает все 24 800 строк июля и фильтрует status = 'pending')
EXPLAIN (ANALYZE, BUFFERS)
SELECT booking_id, booking_code, space_id, user_id, booking_period
FROM booking
WHERE status = 'pending'
  AND lower(booking_period) >= '2025-07-01 00:00+00'
  AND lower(booking_period) <  '2025-08-01 00:00+00';

-- Q3b через функциональный B-tree
EXPLAIN (ANALYZE, BUFFERS)
SELECT space_id,
       count(*) AS bookings_cnt,
       sum(guests_count) AS total_guests
FROM booking
WHERE lower(booking_period) >= '2025-07-01 00:00+00'
  AND lower(booking_period) <  '2025-08-01 00:00+00'
GROUP BY space_id
ORDER BY bookings_cnt DESC;

-- -----------------------------------------------------------------------------
-- Индекс 4: Составной B-tree по (status, lower(booking_period))
-- Порядок колонок: равенство (status = 'pending') -> диапазон (lower(booking_period)).
-- -----------------------------------------------------------------------------
CREATE INDEX idx_booking_status_starts_btree
    ON booking (status, lower(booking_period));

ANALYZE booking;

-- Q2 через составной B-tree
EXPLAIN (ANALYZE, BUFFERS)
SELECT booking_id, booking_code, space_id, user_id, booking_period
FROM booking
WHERE status = 'pending'
  AND lower(booking_period) >= '2025-07-01 00:00+00'
  AND lower(booking_period) <  '2025-08-01 00:00+00';

-- -----------------------------------------------------------------------------
-- Индекс 5: Частичный B-tree (Partial Index) для редкого статуса pending (~1% строк)
-- В ~100 раз компактнее составного B-tree и не тратит ресурсы на 99% остальных статусов.
-- -----------------------------------------------------------------------------
CREATE INDEX idx_booking_pending_starts_partial
    ON booking (lower(booking_period))
    WHERE status = 'pending';

ANALYZE booking;

-- Q2 при наличии частичного индекса (планировщик выбирает компактный partial index)
EXPLAIN (ANALYZE, BUFFERS)
SELECT booking_id, booking_code, space_id, user_id, booking_period
FROM booking
WHERE status = 'pending'
  AND lower(booking_period) >= '2025-07-01 00:00+00'
  AND lower(booking_period) <  '2025-08-01 00:00+00';

-- -----------------------------------------------------------------------------
-- Индекс 6: Покрывающий B-tree с INCLUDE (Covering Index) для агрегата Q3a
-- Важный нюанс планировщика PostgreSQL 16 (check_index_only): поскольку ключ
-- индекса содержит выражение lower(booking_period), исходный столбец booking_period
-- должен присутствовать в INCLUDE, чтобы планировщик разрешил Index Only Scan.
-- После VACUUM ANALYZE карта видимости (Visibility Map) актуальна -> Heap Fetches: 0.
-- -----------------------------------------------------------------------------
CREATE INDEX idx_booking_space_starts_inc
    ON booking (space_id, lower(booking_period))
    INCLUDE (guests_count, status, booking_period);

VACUUM ANALYZE booking;

-- Q3a через покрывающий индекс (ожидается Index Only Scan, Heap Fetches: 0)
EXPLAIN (ANALYZE, BUFFERS)
SELECT space_id,
       count(*) AS bookings_cnt,
       sum(guests_count) AS total_guests
FROM booking
WHERE space_id = (SELECT space_id FROM space WHERE code = 'RM-015')
  AND lower(booking_period) >= '2025-07-01 00:00+00'
  AND lower(booking_period) <  '2025-08-01 00:00+00'
GROUP BY space_id;

-- Восстанавливаем BRIN для итоговой сравнительной таблицы размеров всех 6 индексов
CREATE INDEX idx_booking_starts_brin
    ON booking USING brin (lower(booking_period))
    WITH (pages_per_range = 32);

ANALYZE booking;

-- -----------------------------------------------------------------------------
-- Контрольный антипример: когда индекс НЕ выгоден (низкая селективность, 75% строк)
-- Даже при наличии idx_booking_status_starts_btree планировщик осознанно выбирает
-- Parallel Seq Scan для status = 'completed' (225 000 из 300 000 строк).
-- -----------------------------------------------------------------------------
EXPLAIN (ANALYZE, BUFFERS)
SELECT count(*) AS completed_cnt,
       sum(guests_count) AS total_guests
FROM booking
WHERE status = 'completed';

-- =============================================================================
-- ИТОГОВОЕ СРАВНЕНИЕ РАЗМЕРОВ ВСЕХ ИНДЕКСОВ ТАБЛИЦЫ booking
-- =============================================================================
SELECT
    c.relname AS index_name,
    am.amname AS method,
    pg_relation_size(c.oid) AS size_bytes,
    pg_size_pretty(pg_relation_size(c.oid)) AS size_pretty,
    pg_get_indexdef(c.oid) AS definition
FROM pg_index i
JOIN pg_class c   ON c.oid = i.indexrelid
JOIN pg_class tbl ON tbl.oid = i.indrelid
JOIN pg_am am     ON am.oid = c.relam
WHERE tbl.relname = 'booking'
ORDER BY pg_relation_size(c.oid) DESC;
