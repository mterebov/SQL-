-- =============================================================================
-- Практика 5, Часть 3. Защита от двойного бронирования (два подхода)
-- Проект: «Coworking Hub» (PostgreSQL 16)
-- =============================================================================
--
-- Установка функций в БД:
--   docker compose exec -T db psql -U app -d coworking -v ON_ERROR_STOP=1 < queries/05_double_booking.sql
--
-- В файле реализованы два подхода к предотвращению двойного бронирования одного
-- пространства (space_id) на пересекающиеся интервалы (booking_period):
--   1. book_space_pessimistic(...) — пессимистическая блокировка родительской
--      строки space (SELECT ... FROM space WHERE space_id = ... FOR UPDATE)
--      + проверка EXISTS + INSERT.
--   2. book_space_exclude(...)     — декларативное ограничение EXCLUDE USING gist
--      (excl_booking_no_overlap из schema.sql) + перехват SQLSTATE 23P01
--      (exclusion_violation).
-- =============================================================================


-- =============================================================================
-- ПОДХОД 1. ПЕССИМИСТИЧЕСКАЯ БЛОКИРОВКА РОДИТЕЛЬСКОГО РЕСУРСА (FOR UPDATE)
-- =============================================================================
-- Почему НЕЛЬЗЯ делать SELECT ... FROM booking WHERE space_id = $1
-- AND booking_period && $2 FOR UPDATE на свободном слоте:
--   Оператор FOR UPDATE блокирует только УЖЕ СУЩЕСТВУЮЩИЕ строки, попавшие в
--   результирующую выборку. Если слот свободен, запрос к таблице booking
--   возвращает 0 строк в обеих параллельных транзакциях T1 и T2. Ни одна
--   строковая блокировка не устанавливается, обе транзакции считают слот
--   свободным и одновременно выполняют INSERT — возникает состояние гонки
--   (TOCTOU: Time-of-Check to Time-of-Use), которое при отсутствии EXCLUDE
--   приводит к двойному бронированию.
--
-- Решение: блокировать всегда существующую родительскую строку бронируемого
-- ресурса в таблице space (WHERE space_id = p_space_id FOR UPDATE). Все
-- параллельные транзакции для данного space_id сериализуются на этой строке.
-- Важный нюанс: на уровне READ COMMITTED после снятия блокировки T1 второй
-- запрос IF EXISTS в T2 получает свежий снимок и гарантированно видит только
-- что зафиксированную бронь T1.

CREATE OR REPLACE FUNCTION book_space_pessimistic(
    p_space_id     BIGINT,
    p_user_id      BIGINT,
    p_booking_code TEXT,
    p_period       TSTZRANGE,
    p_guests       INT DEFAULT 1
)
RETURNS TABLE (
    ok         BOOLEAN,
    booking_id BIGINT,
    message    TEXT
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_space_status   TEXT;
    v_is_bookable    BOOLEAN;
    v_new_booking_id BIGINT;
BEGIN
    -- 1. Захватываем исключительную строковую блокировку на родительском ресурсе space.
    SELECT s.status, s.is_bookable
      INTO v_space_status, v_is_bookable
      FROM space AS s
     WHERE s.space_id = p_space_id
       FOR UPDATE;

    IF NOT FOUND THEN
        RETURN QUERY SELECT false, NULL::BIGINT, 'ERROR: пространство не найдено';
        RETURN;
    END IF;

    IF NOT v_is_bookable OR v_space_status <> 'active' THEN
        RETURN QUERY SELECT false, NULL::BIGINT,
            format(
                'ERROR: пространство недоступно для бронирования (is_bookable=%s, status=%s)',
                v_is_bookable,
                v_space_status
            );
        RETURN;
    END IF;

    -- 2. Проверяем наличие пересекающихся активных броней под защитой блокировки space.
    IF EXISTS (
        SELECT 1
          FROM booking AS b
         WHERE b.space_id = p_space_id
           AND b.status IN ('pending', 'confirmed', 'checked_in')
           AND b.booking_period && p_period
    ) THEN
        RETURN QUERY SELECT false, NULL::BIGINT, 'CONFLICT: слот уже занят (pessimistic lock)';
        RETURN;
    END IF;

    -- 3. Вставляем новую бронь.
    INSERT INTO booking (
        booking_code,
        space_id,
        user_id,
        booking_period,
        guests_count,
        status
    )
    VALUES (
        p_booking_code,
        p_space_id,
        p_user_id,
        p_period,
        p_guests,
        'confirmed'
    )
    RETURNING booking.booking_id INTO v_new_booking_id;

    RETURN QUERY SELECT true, v_new_booking_id, 'OK: бронирование создано (pessimistic lock)';
END;
$$;

COMMENT ON FUNCTION book_space_pessimistic(BIGINT, BIGINT, TEXT, TSTZRANGE, INT)
    IS 'Бронирование пространства с пессимистической блокировкой родительской строки space (FOR UPDATE) и проверкой пересечения.';


-- =============================================================================
-- ПОДХОД 2. ДЕКЛАРАТИВНОЕ ОГРАНИЧЕНИЕ EXCLUDE USING gist + ОБРАБОТКА 23P01
-- =============================================================================
-- В таблице booking (schema.sql) уже действует ограничение целостности:
--   CONSTRAINT excl_booking_no_overlap EXCLUDE USING gist (
--       space_id WITH =,
--       booking_period WITH &&
--   ) WHERE (status IN ('pending', 'confirmed', 'checked_in'))
--
-- Функция сразу выполняет INSERT без предварительной блокировки строки space.
-- Если параллельная транзакция пытается вставить непересекающийся слот для той
-- же комнаты, обе вставки выполняются параллельно (FK берёт лишь FOR KEY SHARE
-- на space). Если слоты пересекаются, вторая транзакция получает ошибку
-- SQLSTATE 23P01 (exclusion_violation), которая перехватывается и преобразуется
-- в структурированный отказ CONFLICT.

CREATE OR REPLACE FUNCTION book_space_exclude(
    p_space_id     BIGINT,
    p_user_id      BIGINT,
    p_booking_code TEXT,
    p_period       TSTZRANGE,
    p_guests       INT DEFAULT 1
)
RETURNS TABLE (
    ok         BOOLEAN,
    booking_id BIGINT,
    message    TEXT
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_new_booking_id BIGINT;
BEGIN
    INSERT INTO booking (
        booking_code,
        space_id,
        user_id,
        booking_period,
        guests_count,
        status
    )
    VALUES (
        p_booking_code,
        p_space_id,
        p_user_id,
        p_period,
        p_guests,
        'confirmed'
    )
    RETURNING booking.booking_id INTO v_new_booking_id;

    RETURN QUERY SELECT true, v_new_booking_id, 'OK: бронирование создано (EXCLUDE constraint)';
EXCEPTION
    WHEN exclusion_violation THEN
        -- SQLSTATE 23P01: нарушено ограничение excl_booking_no_overlap
        RETURN QUERY SELECT false, NULL::BIGINT, 'CONFLICT: слот уже занят (SQLSTATE 23P01)';
    WHEN deadlock_detected THEN
        -- SQLSTATE 40P01: одновременная (до микросекунды) вставка в один и тот же
        -- свободный слот вызвала взаимное ожидание XID при проверке GiST-ограничения
        RETURN QUERY SELECT false, NULL::BIGINT, 'CONFLICT: конкурентная вставка в тот же слот (SQLSTATE 40P01)';
END;
$$;

COMMENT ON FUNCTION book_space_exclude(BIGINT, BIGINT, TEXT, TSTZRANGE, INT)
    IS 'Бронирование пространства через ограничение excl_booking_no_overlap (EXCLUDE USING gist) с перехватом SQLSTATE 23P01.';


-- =============================================================================
-- ИНТЕРАКТИВНАЯ ПРОВЕРКА В ДВУХ СЕССИЯХ psql (ЗАКОММЕНТИРОВАННЫЙ СЦЕНАРИЙ)
-- =============================================================================
--
-- --- Тест A. Подход 1: конкурентная бронь одного слота [10:00, 12:00) ---
-- [T1] BEGIN;
--      SELECT * FROM book_space_pessimistic(
--          4, 1, 'BK-2026-6001',
--          tstzrange('2026-12-15 10:00+03', '2026-12-15 12:00+03', '[)'), 2
--      );
--      -- Вернёт: ok=t, booking_id=<id>, message='OK: бронирование создано (pessimistic lock)'
-- [T2] BEGIN;
--      SELECT * FROM book_space_pessimistic(
--          4, 2, 'BK-2026-6002',
--          tstzrange('2026-12-15 11:00+03', '2026-12-15 13:00+03', '[)'), 3
--      );
--      -- T2 ЖДЁТ снятия FOR UPDATE на строке space_id = 4!
-- [T1] COMMIT;
-- [T2] -- Сразу после COMMIT T1 вернёт:
--      -- ok=f, booking_id=NULL, message='CONFLICT: слот уже занят (pessimistic lock)'
--      COMMIT;
-- [T1] DELETE FROM booking WHERE booking_code IN ('BK-2026-6001', 'BK-2026-6002');
--
-- --- Тест B. Подход 2: конкурентная бронь одного слота [10:00, 12:00) ---
-- [T1] BEGIN;
--      SELECT * FROM book_space_exclude(
--          4, 1, 'BK-2026-6011',
--          tstzrange('2026-12-15 10:00+03', '2026-12-15 12:00+03', '[)'), 2
--      );
--      -- Вернёт: ok=t, booking_id=<id>, message='OK: бронирование создано (EXCLUDE constraint)'
-- [T2] BEGIN;
--      SELECT * FROM book_space_exclude(
--          4, 2, 'BK-2026-6012',
--          tstzrange('2026-12-15 11:00+03', '2026-12-15 13:00+03', '[)'), 3
--      );
--      -- T2 ждёт завершения транзакции T1 (ShareLock на XID T1 в GiST-индексе)
-- [T1] COMMIT;
-- [T2] -- Сразу после COMMIT T1 срабатывает excl_booking_no_overlap (23P01),
--      -- функция перехватывает ошибку и возвращает:
--      -- ok=f, booking_id=NULL, message='CONFLICT: слот уже занят (SQLSTATE 23P01)'
--      COMMIT;
-- [T1] DELETE FROM booking WHERE booking_code IN ('BK-2026-6011', 'BK-2026-6012');
--
-- --- Тест C. Снимок активных блокировок pg_locks во время удержания транзакции ---
-- SELECT l.pid, a.application_name, l.locktype,
--        COALESCE(l.relation::regclass::text, '-') AS relation,
--        l.mode, l.granted, l.tuple
--   FROM pg_locks AS l
--   JOIN pg_stat_activity AS a ON a.pid = l.pid
--  WHERE a.datname = 'coworking'
--    AND l.pid <> pg_backend_pid()
--  ORDER BY l.pid, l.locktype, relation, l.mode;
