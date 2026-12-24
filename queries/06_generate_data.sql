-- Практика 6, Часть 1. Генерация 300 000 бронирований для нагрузочных экспериментов с индексами и партиционированием.
-- Соблюдает ВСЕ ограничения целостности из schema.sql (включая EXCLUDE USING gist, CHECK, UNIQUE и FK).
--
-- Запуск после применения schema.sql:
--   docker compose exec -T db psql -U app -d coworking -v ON_ERROR_STOP=1 < queries/06_generate_data.sql

BEGIN;

-- -----------------------------------------------------------------------------
-- 1. Очистка зависимых таблиц и бронирований для строго воспроизводимых 300 000 строк
-- -----------------------------------------------------------------------------
TRUNCATE TABLE
    payment_item,
    payment,
    booking_amenity,
    booking
RESTART IDENTITY;

-- -----------------------------------------------------------------------------
-- 2. Справочник пользователей: 5 000 записей (100 сотрудников staff + 4 900 резидентов member)
-- -----------------------------------------------------------------------------
INSERT INTO app_user (email, full_name, role)
SELECT
    'user_' || lpad(i::text, 4, '0') || '@coworking.ru' AS email,
    CASE
        WHEN i <= 100 THEN 'Сотрудник #' || lpad(i::text, 3, '0')
        ELSE 'Резидент #' || lpad(i::text, 4, '0')
    END AS full_name,
    CASE
        WHEN i <= 100 THEN 'staff'
        ELSE 'member'
    END AS role
FROM generate_series(1, 5000) AS g(i)
ON CONFLICT (email) DO NOTHING;

-- -----------------------------------------------------------------------------
-- 3. Иерархия пространств: 1 филиал -> 4 зоны -> 100 бронируемых комнат (RM-001 .. RM-100)
-- -----------------------------------------------------------------------------
INSERT INTO space (parent_space_id, code, name, space_type, is_bookable, capacity, hourly_rate, status)
VALUES (NULL, 'BR-HUB-01', 'Филиал «Центральный Хаб»', 'branch', false, NULL, 0.00, 'active')
ON CONFLICT (code) DO NOTHING;

INSERT INTO space (parent_space_id, code, name, space_type, is_bookable, capacity, hourly_rate, status)
SELECT
    (SELECT space_id FROM space WHERE code = 'BR-HUB-01'),
    'ZN-HUB-0' || z::text,
    'Рабочая зона #' || z::text,
    'zone',
    false,
    100,
    0.00,
    'active'
FROM generate_series(1, 4) AS g(z)
ON CONFLICT (code) DO NOTHING;

WITH zones AS (
    SELECT space_id, row_number() OVER (ORDER BY code) AS zone_idx
    FROM space
    WHERE code ~ '^ZN-HUB-[0-9]{2}$'
),
rooms_src AS (
    SELECT
        r,
        1 + ((r - 1) % 4) AS zone_idx,
        1 + ((r * 7) % 20) AS cap,
        (400 + ((r - 1) % 24) * 200)::numeric(10, 2) AS rate
    FROM generate_series(1, 100) AS g(r)
)
INSERT INTO space (parent_space_id, code, name, space_type, is_bookable, capacity, hourly_rate, status)
SELECT
    z.space_id,
    'RM-' || lpad(rs.r::text, 3, '0'),
    CASE
        WHEN rs.cap = 1   THEN 'Рабочее место RM-' || lpad(rs.r::text, 3, '0')
        WHEN rs.cap <= 12 THEN 'Переговорная RM-' || lpad(rs.r::text, 3, '0')
        ELSE 'Конференц-зал RM-' || lpad(rs.r::text, 3, '0')
    END,
    CASE
        WHEN rs.cap = 1   THEN 'desk'
        WHEN rs.cap <= 12 THEN 'meeting_room'
        ELSE 'conference_hall'
    END,
    true,
    rs.cap,
    rs.rate,
    'active'
FROM rooms_src rs
JOIN zones z ON z.zone_idx = rs.zone_idx
ON CONFLICT (code) DO NOTHING;

-- -----------------------------------------------------------------------------
-- 4. Генерация ровно 300 000 строк в booking (100 комнат × 3 000 слотов)
--    - Шаг слота: 3 часа, длительность: 2 часа -> 1 час буфера между слотами,
--      поэтому конфликты с excl_booking_no_overlap математически невозможны.
--    - Период: 2025-01-01 00:00+00 .. 2026-01-10 23:00+00 (12.5 месяцев).
--    - Распределение статусов через биекцию (room_idx * 31 + slot_idx * 17) % 100:
--        0       (1%  =   3 000) -> pending
--        1..3    (3%  =   9 000) -> checked_in
--        4..9    (6%  =  18 000) -> confirmed
--        10..14  (5%  =  15 000) -> expired
--        15..24  (10% =  30 000) -> cancelled
--        25..99  (75% = 225 000) -> completed
--    - ORDER BY slot_idx, room_idx укладывает строки в куче хронологически
--      (физическая корреляция по времени ~ 1.0 — ключевое условие эффективности BRIN).
-- -----------------------------------------------------------------------------
WITH rooms AS (
    SELECT space_id, capacity, row_number() OVER (ORDER BY code) AS room_idx
    FROM space
    WHERE code ~ '^RM-[0-9]{3}$'
),
users AS (
    SELECT user_id, row_number() OVER (ORDER BY email) AS user_idx
    FROM app_user
    WHERE email ~ '^user_[0-9]{4}@coworking\.ru$'
),
staff AS (
    SELECT user_id, row_number() OVER (ORDER BY email) AS staff_idx
    FROM app_user
    WHERE email ~ '^user_[0-9]{4}@coworking\.ru$'
      AND role = 'staff'
),
raw_grid AS (
    SELECT
        s.slot_idx,
        r.room_idx,
        r.space_id,
        r.capacity,
        (TIMESTAMPTZ '2025-01-01 00:00:00+00' + (s.slot_idx * INTERVAL '3 hours')) AS start_ts,
        (r.room_idx * 31 + s.slot_idx * 17) % 100 AS bucket,
        1 + ((s.slot_idx * 13 + r.room_idx * 53) % 5000) AS user_idx,
        1 + ((s.slot_idx + r.room_idx) % 100) AS staff_idx
    FROM generate_series(0, 2999) AS s(slot_idx)
    CROSS JOIN rooms r
),
enriched AS (
    SELECT
        g.slot_idx,
        g.room_idx,
        'BK-' || extract(year FROM g.start_ts AT TIME ZONE 'UTC')::int::text
              || '-' || lpad((g.slot_idx * 100 + g.room_idx)::text, 6, '0') AS booking_code,
        g.space_id,
        u.user_id,
        CASE
            WHEN g.bucket BETWEEN 1 AND 3 OR g.bucket >= 25 THEN st.user_id
            ELSE NULL
        END AS checked_in_by,
        tstzrange(g.start_ts, g.start_ts + INTERVAL '2 hours', '[)') AS booking_period,
        1 + ((g.slot_idx * 7 + g.room_idx * 3) % g.capacity) AS guests_count,
        CASE
            WHEN g.bucket = 0               THEN 'pending'
            WHEN g.bucket BETWEEN 1 AND 3   THEN 'checked_in'
            WHEN g.bucket BETWEEN 4 AND 9   THEN 'confirmed'
            WHEN g.bucket BETWEEN 10 AND 14 THEN 'expired'
            WHEN g.bucket BETWEEN 15 AND 24 THEN 'cancelled'
            ELSE 'completed'
        END AS status,
        g.start_ts - INTERVAL '2 days' + ((g.room_idx % 24) * INTERVAL '1 hour') AS created_at
    FROM raw_grid g
    JOIN users u  ON u.user_idx = g.user_idx
    JOIN staff st ON st.staff_idx = g.staff_idx
)
INSERT INTO booking (
    booking_code,
    space_id,
    user_id,
    checked_in_by,
    booking_period,
    guests_count,
    status,
    created_at
)
SELECT
    booking_code,
    space_id,
    user_id,
    checked_in_by,
    booking_period,
    guests_count,
    status,
    created_at
FROM enriched
ORDER BY slot_idx, room_idx;

COMMIT;

-- -----------------------------------------------------------------------------
-- 5. Обновление статистики и карты видимости (Visibility Map) вне транзакции
-- -----------------------------------------------------------------------------
VACUUM ANALYZE app_user;
VACUUM ANALYZE space;
VACUUM ANALYZE booking;

-- -----------------------------------------------------------------------------
-- 6. Контрольная статистика сгенерированного датасета
-- -----------------------------------------------------------------------------
SELECT
    count(*) AS total_bookings,
    min(lower(booking_period)) AS min_start,
    max(upper(booking_period)) AS max_end,
    pg_size_pretty(pg_relation_size('booking')) AS table_size,
    pg_size_pretty(pg_indexes_size('booking')) AS indexes_size,
    pg_size_pretty(pg_total_relation_size('booking')) AS total_size,
    round(
        corr(
            extract(epoch FROM lower(booking_period)),
            split_part(btrim(ctid::text, '()'), ',', 1)::double precision
        )::numeric,
        4
    ) AS time_page_correlation
FROM booking;

SELECT
    status,
    count(*) AS rows_cnt,
    round(100.0 * count(*) / sum(count(*)) OVER (), 2) AS pct
FROM booking
GROUP BY status
ORDER BY rows_cnt DESC;

SELECT
    to_char(lower(booking_period) AT TIME ZONE 'UTC', 'YYYY-MM') AS booking_month,
    count(*) AS rows_cnt
FROM booking
GROUP BY 1
ORDER BY 1;
