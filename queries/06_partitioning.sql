-- Практика 6, Часть 4. Декларативное партиционирование таблицы booking по месяцам
-- и проверка partition pruning (plan-time, run-time и антипаттерн).
--
-- Запуск после генерации данных (queries/06_generate_data.sql):
--   docker compose exec -T db psql -U app -d coworking -v ON_ERROR_STOP=1 < queries/06_partitioning.sql

SET TIME ZONE 'UTC';

-- =============================================================================
-- 1. Создание декларативно партиционированной таблицы booking_part
-- =============================================================================
DROP TABLE IF EXISTS booking_part CASCADE;

CREATE TABLE booking_part (
    booking_id     BIGINT      NOT NULL,
    booking_code   TEXT        NOT NULL
                               CONSTRAINT chk_booking_part_code CHECK (booking_code ~ '^BK-[0-9]{4}-[0-9]{4,}$'),
    space_id       BIGINT      NOT NULL
                               CONSTRAINT fk_booking_part_space REFERENCES space(space_id) ON DELETE RESTRICT,
    user_id        BIGINT      NOT NULL
                               CONSTRAINT fk_booking_part_user REFERENCES app_user(user_id) ON DELETE RESTRICT,
    checked_in_by  BIGINT      NULL
                               CONSTRAINT fk_booking_part_checked_in_by REFERENCES app_user(user_id) ON DELETE SET NULL,
    starts_at      TIMESTAMPTZ NOT NULL,
    ends_at        TIMESTAMPTZ NOT NULL,
    booking_period TSTZRANGE   NOT NULL,
    guests_count   INT         NOT NULL DEFAULT 1
                               CONSTRAINT chk_booking_part_guests CHECK (guests_count > 0),
    status         TEXT        NOT NULL DEFAULT 'pending'
                               CONSTRAINT chk_booking_part_status CHECK (status IN ('pending', 'confirmed', 'checked_in', 'completed', 'cancelled', 'expired')),
    created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),

    -- Ключ партиционирования (starts_at) ОБЯЗАН входить в PRIMARY KEY и все UNIQUE-ограничения:
    -- в PostgreSQL нет глобальных индексов поверх всех партиций, поэтому уникальность
    -- проверяется локально внутри каждой партиции, что гарантирует глобальную уникальность
    -- только при включении ключа партиционирования в ключ ограничения.
    -- По той же причине ограничение EXCLUDE USING gist нельзя объявить глобально на родителе
    -- (его задают локально на партициях либо страхуют на уровне приложения для броней на стыке месяцев).
    CONSTRAINT pk_booking_part PRIMARY KEY (booking_id, starts_at),
    CONSTRAINT uq_booking_part_code UNIQUE (booking_code, starts_at),
    CONSTRAINT chk_booking_part_interval CHECK (
        ends_at > starts_at
        AND booking_period = tstzrange(starts_at, ends_at, '[)')
    )
) PARTITION BY RANGE (starts_at);

-- =============================================================================
-- 2. Создание 13 месячных партиций (2025-01 .. 2026-01) + DEFAULT-партиция
-- =============================================================================
CREATE TABLE booking_part_2025_01 PARTITION OF booking_part
    FOR VALUES FROM ('2025-01-01 00:00:00+00') TO ('2025-02-01 00:00:00+00');

CREATE TABLE booking_part_2025_02 PARTITION OF booking_part
    FOR VALUES FROM ('2025-02-01 00:00:00+00') TO ('2025-03-01 00:00:00+00');

CREATE TABLE booking_part_2025_03 PARTITION OF booking_part
    FOR VALUES FROM ('2025-03-01 00:00:00+00') TO ('2025-04-01 00:00:00+00');

CREATE TABLE booking_part_2025_04 PARTITION OF booking_part
    FOR VALUES FROM ('2025-04-01 00:00:00+00') TO ('2025-05-01 00:00:00+00');

CREATE TABLE booking_part_2025_05 PARTITION OF booking_part
    FOR VALUES FROM ('2025-05-01 00:00:00+00') TO ('2025-06-01 00:00:00+00');

CREATE TABLE booking_part_2025_06 PARTITION OF booking_part
    FOR VALUES FROM ('2025-06-01 00:00:00+00') TO ('2025-07-01 00:00:00+00');

CREATE TABLE booking_part_2025_07 PARTITION OF booking_part
    FOR VALUES FROM ('2025-07-01 00:00:00+00') TO ('2025-08-01 00:00:00+00');

CREATE TABLE booking_part_2025_08 PARTITION OF booking_part
    FOR VALUES FROM ('2025-08-01 00:00:00+00') TO ('2025-09-01 00:00:00+00');

CREATE TABLE booking_part_2025_09 PARTITION OF booking_part
    FOR VALUES FROM ('2025-09-01 00:00:00+00') TO ('2025-10-01 00:00:00+00');

CREATE TABLE booking_part_2025_10 PARTITION OF booking_part
    FOR VALUES FROM ('2025-10-01 00:00:00+00') TO ('2025-11-01 00:00:00+00');

CREATE TABLE booking_part_2025_11 PARTITION OF booking_part
    FOR VALUES FROM ('2025-11-01 00:00:00+00') TO ('2025-12-01 00:00:00+00');

CREATE TABLE booking_part_2025_12 PARTITION OF booking_part
    FOR VALUES FROM ('2025-12-01 00:00:00+00') TO ('2026-01-01 00:00:00+00');

CREATE TABLE booking_part_2026_01 PARTITION OF booking_part
    FOR VALUES FROM ('2026-01-01 00:00:00+00') TO ('2026-02-01 00:00:00+00');

CREATE TABLE booking_part_default PARTITION OF booking_part
    DEFAULT;

-- =============================================================================
-- 3. Перенос всех 300 000 строк из booking в booking_part
-- =============================================================================
INSERT INTO booking_part (
    booking_id,
    booking_code,
    space_id,
    user_id,
    checked_in_by,
    starts_at,
    ends_at,
    booking_period,
    guests_count,
    status,
    created_at
)
SELECT
    booking_id,
    booking_code,
    space_id,
    user_id,
    checked_in_by,
    lower(booking_period) AS starts_at,
    upper(booking_period) AS ends_at,
    booking_period,
    guests_count,
    status,
    created_at
FROM booking
ORDER BY lower(booking_period), space_id;

VACUUM ANALYZE booking_part;

-- =============================================================================
-- 4. Локальный индекс на партиционированной таблице
--    PostgreSQL автоматически создаёт дочерние индексы на каждой из 14 партиций.
-- =============================================================================
CREATE INDEX idx_booking_part_space_starts
    ON booking_part (space_id, starts_at);

ANALYZE booking_part;

-- Распределение строк и размеров по партициям
SELECT
    child.relname AS partition_name,
    pg_get_expr(child.relpartbound, child.oid) AS bounds,
    child.reltuples::bigint AS est_rows,
    pg_size_pretty(pg_relation_size(child.oid)) AS table_size,
    pg_size_pretty(pg_indexes_size(child.oid)) AS indexes_size
FROM pg_inherits inh
JOIN pg_class parent ON parent.oid = inh.inhparent
JOIN pg_class child  ON child.oid = inh.inhrelid
WHERE parent.relname = 'booking_part'
ORDER BY child.relname;

-- Точный подсчёт строк по партициям (проверяем: сумма = 300 000, default пуст)
SELECT
    tableoid::regclass AS partition_name,
    count(*) AS exact_rows,
    min(starts_at) AS min_starts_at,
    max(starts_at) AS max_starts_at
FROM booking_part
GROUP BY tableoid
ORDER BY tableoid::regclass::text;

-- Проверка автоматического размножения локального индекса на все партиции
SELECT count(*) AS child_space_starts_indexes
FROM pg_inherits inh
JOIN pg_class parent ON parent.oid = inh.inhparent
WHERE parent.relname = 'idx_booking_part_space_starts';

-- =============================================================================
-- 5. Демонстрация Partition Pruning в EXPLAIN (ANALYZE, BUFFERS)
-- =============================================================================

-- 5.1 Static (plan-time) pruning: сводный агрегат за июль 2025 (аналог Q3b)
-- Планировщик отбрасывает 13 из 14 партиций ещё на этапе планирования и сканирует
-- только booking_part_2025_07 (~24 800 строк вместо 300 000).
EXPLAIN (ANALYZE, BUFFERS)
SELECT space_id,
       count(*) AS bookings_cnt,
       sum(guests_count) AS total_guests
FROM booking_part
WHERE starts_at >= '2025-07-01 00:00:00+00'
  AND starts_at <  '2025-08-01 00:00:00+00'
GROUP BY space_id
ORDER BY bookings_cnt DESC;

-- 5.1b Static pruning + локальный индекс на одной партиции (аналог Q3a)
-- Планировщик обращается только к локальному индексу booking_part_2025_07_space_id_starts_at_idx.
EXPLAIN (ANALYZE, BUFFERS)
SELECT space_id,
       count(*) AS bookings_cnt,
       sum(guests_count) AS total_guests
FROM booking_part
WHERE space_id = (SELECT space_id FROM space WHERE code = 'RM-015')
  AND starts_at >= '2025-07-01 00:00:00+00'
  AND starts_at <  '2025-08-01 00:00:00+00'
GROUP BY space_id;

-- 5.2 Run-time pruning (Subplans Removed: 13)
-- Для параметризованного generic-плана границы периода неизвестны на этапе планирования,
-- поэтому планировщик строит Append по всем 14 партициям, а исполнитель отбрасывает
-- 13 лишних партиций в рантайме (строка "Subplans Removed: 13").
DEALLOCATE ALL;
SET plan_cache_mode = force_generic_plan;

PREPARE q_month(timestamptz, timestamptz) AS
SELECT space_id,
       count(*) AS bookings_cnt,
       sum(guests_count) AS total_guests
FROM booking_part
WHERE starts_at >= $1
  AND starts_at <  $2
GROUP BY space_id
ORDER BY bookings_cnt DESC;

EXPLAIN (ANALYZE, BUFFERS)
EXECUTE q_month('2025-07-01 00:00:00+00', '2025-08-01 00:00:00+00');

DEALLOCATE q_month;
RESET plan_cache_mode;

-- 5.3 Антипаттерн: выражение поверх ключа партиционирования отключает pruning!
-- date_trunc('month', starts_at) не позволяет вывести границы диапазона starts_at,
-- поэтому PostgreSQL вынужден сканировать все 14 партиций (300 000 строк).
EXPLAIN (ANALYZE, BUFFERS)
SELECT space_id,
       count(*) AS bookings_cnt,
       sum(guests_count) AS total_guests
FROM booking_part
WHERE date_trunc('month', starts_at) = '2025-07-01 00:00+00'::timestamptz
GROUP BY space_id
ORDER BY bookings_cnt DESC;

-- Примечание по эксплуатации: архивация устаревших месяцев выполняется мгновенно без раздувания
-- (bloat) и тяжёлого VACUUM через ALTER TABLE booking_part DETACH PARTITION booking_part_2025_01;
-- с последующим архивным выгрузом или DROP TABLE.
