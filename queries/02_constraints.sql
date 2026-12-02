-- Позитивные и негативные тесты ВСЕХ ограничений целостности из schema.sql (Практика 2, Часть 3).
-- Запускается после применения schema.sql:
--   docker compose exec -T db psql -U app -d coworking -v ON_ERROR_STOP=1 < queries/02_constraints.sql

-- =============================================================================
-- РАЗДЕЛ 1. ПОЗИТИВНЫЕ ТЕСТЫ (согласованный набор данных во всех 8 таблицах)
-- =============================================================================

-- Сброс данных для воспроизводимого повторного запуска скрипта
TRUNCATE TABLE
    payment_item,
    payment,
    booking_amenity,
    amenity,
    booking,
    space,
    user_phone,
    app_user
RESTART IDENTITY CASCADE;

-- 1.1 Пользователи (все допустимые роли: guest, member, staff, admin)
INSERT INTO app_user (email, full_name, role) VALUES
    ('ivan.petrov@coworking.ru',      'Иван Петров',       'member'),
    ('anna.smirnova@coworking.ru',    'Анна Смирнова',     'member'),
    ('elena.kuznetsova@coworking.ru', 'Елена Кузнецова',   'staff'),
    ('admin@coworking.ru',            'Дмитрий Соколов',   'admin'),
    ('guest@example.org',             'Олег Гостев',       'guest');

-- 1.2 Телефоны пользователей (один основной + несколько дополнительных)
INSERT INTO user_phone (user_id, phone, is_primary) VALUES
    ((SELECT user_id FROM app_user WHERE email = 'ivan.petrov@coworking.ru'),   '+79111234567', true),
    ((SELECT user_id FROM app_user WHERE email = 'ivan.petrov@coworking.ru'),   '+79117654321', false),
    ((SELECT user_id FROM app_user WHERE email = 'ivan.petrov@coworking.ru'),   '+79210000001', false),
    ((SELECT user_id FROM app_user WHERE email = 'anna.smirnova@coworking.ru'), '+79991112233', true);

-- 1.3 Иерархия пространств: филиал -> зона -> переговорная / рабочее место / конференц-зал
INSERT INTO space (parent_space_id, code, name, space_type, is_bookable, capacity, hourly_rate, status) VALUES
    (NULL, 'BR-SPB-01', 'Филиал на Невском', 'branch', false, NULL, 0.00, 'active');

INSERT INTO space (parent_space_id, code, name, space_type, is_bookable, capacity, hourly_rate, status) VALUES
    ((SELECT space_id FROM space WHERE code = 'BR-SPB-01'), 'ZN-SPB-2F', '2-й этаж — Тихая зона', 'zone', false, 40, 0.00, 'active'),
    ((SELECT space_id FROM space WHERE code = 'BR-SPB-01'), 'CH-101',    'Зал «Ломоносов»',       'conference_hall', true, 60, 5500.00, 'maintenance');

INSERT INTO space (parent_space_id, code, name, space_type, is_bookable, capacity, hourly_rate, status) VALUES
    ((SELECT space_id FROM space WHERE code = 'ZN-SPB-2F'), 'MR-201', 'Переговорная «Нева»', 'meeting_room', true, 8, 1800.00, 'active'),
    ((SELECT space_id FROM space WHERE code = 'ZN-SPB-2F'), 'DS-205', 'Рабочее место #205',  'desk',         true, 1,  400.00, 'active');

-- 1.4 Дополнительные услуги (включая бесплатную с unit_price = 0.00)
INSERT INTO amenity (sku, name, unit_price) VALUES
    ('PROJ-HD',    'Проектор Full HD',       500.00),
    ('COFF-SET',   'Кофе-брейк на персону',  350.00),
    ('WIFI-GUEST', 'Гостевой Wi-Fi',           0.00);

-- 1.5 Бронирования (включая граничные позитивные сценарии для EXCLUDE USING gist)
-- Базовая активная бронь: MR-201 [10:00, 12:00) с оформленным check-in
INSERT INTO booking (booking_code, space_id, user_id, checked_in_by, booking_period, guests_count, status)
VALUES (
    'BK-2026-0001',
    (SELECT space_id FROM space WHERE code = 'MR-201'),
    (SELECT user_id FROM app_user WHERE email = 'ivan.petrov@coworking.ru'),
    (SELECT user_id FROM app_user WHERE email = 'elena.kuznetsova@coworking.ru'),
    tstzrange('2026-12-10 10:00+03', '2026-12-10 12:00+03', '[)'),
    4,
    'checked_in'
);

-- Позитивный граничный тест EXCLUDE: смежная бронь стык-в-стык [12:00, 14:00) на том же MR-201
INSERT INTO booking (booking_code, space_id, user_id, checked_in_by, booking_period, guests_count, status)
VALUES (
    'BK-2026-0002',
    (SELECT space_id FROM space WHERE code = 'MR-201'),
    (SELECT user_id FROM app_user WHERE email = 'anna.smirnova@coworking.ru'),
    NULL,
    tstzrange('2026-12-10 12:00+03', '2026-12-10 14:00+03', '[)'),
    6,
    'confirmed'
);

-- Отменённая бронь на MR-201 [15:00, 17:00)
INSERT INTO booking (booking_code, space_id, user_id, checked_in_by, booking_period, guests_count, status)
VALUES (
    'BK-2026-0003',
    (SELECT space_id FROM space WHERE code = 'MR-201'),
    (SELECT user_id FROM app_user WHERE email = 'anna.smirnova@coworking.ru'),
    NULL,
    tstzrange('2026-12-10 15:00+03', '2026-12-10 17:00+03', '[)'),
    2,
    'cancelled'
);

-- Позитивный граничный тест EXCLUDE: новая активная бронь поверх отменённой [15:00, 17:00) на MR-201
INSERT INTO booking (booking_code, space_id, user_id, checked_in_by, booking_period, guests_count, status)
VALUES (
    'BK-2026-0004',
    (SELECT space_id FROM space WHERE code = 'MR-201'),
    (SELECT user_id FROM app_user WHERE email = 'ivan.petrov@coworking.ru'),
    NULL,
    tstzrange('2026-12-10 15:00+03', '2026-12-10 17:00+03', '[)'),
    3,
    'pending'
);

-- Позитивный граничный тест EXCLUDE: то же время [10:00, 12:00), но другое пространство DS-205
INSERT INTO booking (booking_code, space_id, user_id, checked_in_by, booking_period, guests_count, status)
VALUES (
    'BK-2026-0005',
    (SELECT space_id FROM space WHERE code = 'DS-205'),
    (SELECT user_id FROM app_user WHERE email = 'ivan.petrov@coworking.ru'),
    NULL,
    tstzrange('2026-12-10 10:00+03', '2026-12-10 12:00+03', '[)'),
    1,
    'confirmed'
);

-- 1.6 Состав дополнительных услуг (M:N)
INSERT INTO booking_amenity (booking_id, amenity_id, quantity, unit_price_at_booking) VALUES
    ((SELECT booking_id FROM booking WHERE booking_code = 'BK-2026-0001'), (SELECT amenity_id FROM amenity WHERE sku = 'PROJ-HD'),    1, 500.00),
    ((SELECT booking_id FROM booking WHERE booking_code = 'BK-2026-0001'), (SELECT amenity_id FROM amenity WHERE sku = 'COFF-SET'),   4, 350.00),
    ((SELECT booking_id FROM booking WHERE booking_code = 'BK-2026-0001'), (SELECT amenity_id FROM amenity WHERE sku = 'WIFI-GUEST'), 1,   0.00);

-- 1.7 Платежи (оплаченный с paid_at и ожидающий оплаты с paid_at IS NULL)
INSERT INTO payment (external_tx_id, booking_id, amount, currency, status, paid_at) VALUES
    ('TX-2026-9001', (SELECT booking_id FROM booking WHERE booking_code = 'BK-2026-0001'), 5500.00, 'RUB', 'paid',    '2026-12-10 09:50+03'),
    ('TX-2026-9002', (SELECT booking_id FROM booking WHERE booking_code = 'BK-2026-0002'), 3600.00, 'RUB', 'pending', NULL);

-- 1.8 Позиции платёжного чека (слабая сущность)
INSERT INTO payment_item (payment_id, item_no, description, quantity, line_amount) VALUES
    ((SELECT payment_id FROM payment WHERE external_tx_id = 'TX-2026-9001'), 1, 'Аренда переговорной «Нева» (2 ч)', 2, 3600.00),
    ((SELECT payment_id FROM payment WHERE external_tx_id = 'TX-2026-9001'), 2, 'Проектор Full HD',                 1,  500.00),
    ((SELECT payment_id FROM payment WHERE external_tx_id = 'TX-2026-9001'), 3, 'Кофе-брейк на персону',            4, 1400.00),
    ((SELECT payment_id FROM payment WHERE external_tx_id = 'TX-2026-9001'), 4, 'Гостевой Wi-Fi',                   1,    0.00);

-- =============================================================================
-- РАЗДЕЛ 2. ПОЗИТИВНЫЕ ТЕСТЫ ССЫЛОЧНОГО ПОВЕДЕНИЯ (ON DELETE CASCADE / SET NULL)
-- =============================================================================

-- Тест: fk_user_phone_user (ON DELETE CASCADE)
-- Ожидается: при удалении пользователя его телефоны удаляются автоматически.
DO $$
DECLARE
    v_user_id BIGINT;
    v_cnt     INT;
BEGIN
    INSERT INTO app_user (email, full_name, role)
    VALUES ('temp.cascade.phone@coworking.ru', 'Временный Клиент', 'guest')
    RETURNING user_id INTO v_user_id;

    INSERT INTO user_phone (user_id, phone, is_primary) VALUES
        (v_user_id, '+79001112233', true),
        (v_user_id, '+79001112234', false);

    DELETE FROM app_user WHERE user_id = v_user_id;

    SELECT count(*) INTO v_cnt FROM user_phone WHERE user_id = v_user_id;
    IF v_cnt <> 0 THEN
        RAISE EXCEPTION 'FAIL: ожидалось каскадное удаление user_phone, осталось строк: %', v_cnt;
    END IF;
    RAISE NOTICE 'PASS [fk_user_phone_user ON DELETE CASCADE] -> дочерние телефоны удалены';
END $$;

-- Тест: fk_booking_checked_in_by (ON DELETE SET NULL)
-- Ожидается: при удалении сотрудника сама бронь сохраняется, а checked_in_by становится NULL.
DO $$
DECLARE
    v_staff_id   BIGINT;
    v_booking_id BIGINT;
    v_checked_by BIGINT;
BEGIN
    INSERT INTO app_user (email, full_name, role)
    VALUES ('temp.staff.setnull@coworking.ru', 'Временный Сотрудник', 'staff')
    RETURNING user_id INTO v_staff_id;

    INSERT INTO booking (booking_code, space_id, user_id, checked_in_by, booking_period, guests_count, status)
    VALUES (
        'BK-2026-8801',
        (SELECT space_id FROM space WHERE code = 'DS-205'),
        (SELECT user_id FROM app_user WHERE email = 'ivan.petrov@coworking.ru'),
        v_staff_id,
        tstzrange('2026-12-18 10:00+03', '2026-12-18 11:00+03', '[)'),
        1,
        'completed'
    )
    RETURNING booking_id INTO v_booking_id;

    DELETE FROM app_user WHERE user_id = v_staff_id;

    SELECT checked_in_by INTO STRICT v_checked_by FROM booking WHERE booking_id = v_booking_id;
    IF v_checked_by IS NOT NULL THEN
        RAISE EXCEPTION 'FAIL: ожидалось обнуление checked_in_by, получено %', v_checked_by;
    END IF;

    DELETE FROM booking WHERE booking_id = v_booking_id;
    RAISE NOTICE 'PASS [fk_booking_checked_in_by ON DELETE SET NULL] -> checked_in_by обнулён, бронь сохранена';
END $$;

-- Тест: fk_booking_amenity_booking (ON DELETE CASCADE)
-- Ожидается: при удалении бронирования строки его доп. услуг удаляются автоматически.
DO $$
DECLARE
    v_booking_id BIGINT;
    v_cnt        INT;
BEGIN
    INSERT INTO booking (booking_code, space_id, user_id, booking_period, guests_count, status)
    VALUES (
        'BK-2026-8802',
        (SELECT space_id FROM space WHERE code = 'DS-205'),
        (SELECT user_id FROM app_user WHERE email = 'ivan.petrov@coworking.ru'),
        tstzrange('2026-12-18 12:00+03', '2026-12-18 13:00+03', '[)'),
        1,
        'cancelled'
    )
    RETURNING booking_id INTO v_booking_id;

    INSERT INTO booking_amenity (booking_id, amenity_id, quantity, unit_price_at_booking)
    VALUES (v_booking_id, (SELECT amenity_id FROM amenity WHERE sku = 'PROJ-HD'), 1, 500.00);

    DELETE FROM booking WHERE booking_id = v_booking_id;

    SELECT count(*) INTO v_cnt FROM booking_amenity WHERE booking_id = v_booking_id;
    IF v_cnt <> 0 THEN
        RAISE EXCEPTION 'FAIL: ожидалось каскадное удаление booking_amenity, осталось строк: %', v_cnt;
    END IF;
    RAISE NOTICE 'PASS [fk_booking_amenity_booking ON DELETE CASCADE] -> состав доп. услуг удалён';
END $$;

-- Тест: fk_payment_item_payment (ON DELETE CASCADE)
-- Ожидается: при удалении платежа позиции чека удаляются автоматически.
DO $$
DECLARE
    v_payment_id BIGINT;
    v_cnt        INT;
BEGIN
    INSERT INTO payment (external_tx_id, booking_id, amount, currency, status)
    VALUES (
        'TX-TEMP-CASCADE-01',
        (SELECT booking_id FROM booking WHERE booking_code = 'BK-2026-0004'),
        1000.00,
        'RUB',
        'failed'
    )
    RETURNING payment_id INTO v_payment_id;

    INSERT INTO payment_item (payment_id, item_no, description, quantity, line_amount) VALUES
        (v_payment_id, 1, 'Тестовая позиция 1', 1, 600.00),
        (v_payment_id, 2, 'Тестовая позиция 2', 1, 400.00);

    DELETE FROM payment WHERE payment_id = v_payment_id;

    SELECT count(*) INTO v_cnt FROM payment_item WHERE payment_id = v_payment_id;
    IF v_cnt <> 0 THEN
        RAISE EXCEPTION 'FAIL: ожидалось каскадное удаление payment_item, осталось строк: %', v_cnt;
    END IF;
    RAISE NOTICE 'PASS [fk_payment_item_payment ON DELETE CASCADE] -> строки чека удалены';
END $$;

-- =============================================================================
-- РАЗДЕЛ 3. НЕГАТИВНЫЕ ТЕСТЫ ДЛЯ КАЖДОГО ОГРАНИЧЕНИЯ ИЗ schema.sql
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 3.1 Таблица app_user
-- -----------------------------------------------------------------------------

-- Тест: pk_app_user | Ожидается: SQLSTATE 23505 (unique_violation), constraint pk_app_user
DO $$
DECLARE
    v_existing_id BIGINT;
    v_constraint  TEXT;
BEGIN
    SELECT user_id INTO v_existing_id FROM app_user LIMIT 1;
    INSERT INTO app_user (user_id, email, full_name, role)
    VALUES (v_existing_id, 'pk.dup@coworking.ru', 'Дубль PK', 'member');
    RAISE EXCEPTION 'FAIL: ожидалось нарушение pk_app_user';
EXCEPTION
    WHEN unique_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'pk_app_user' THEN
            RAISE EXCEPTION 'FAIL: ожидалось pk_app_user, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: uq_app_user_email | Ожидается: SQLSTATE 23505 (unique_violation), constraint uq_app_user_email
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO app_user (email, full_name, role)
    VALUES ('ivan.petrov@coworking.ru', 'Другой Иван', 'member');
    RAISE EXCEPTION 'FAIL: ожидалось нарушение uq_app_user_email';
EXCEPTION
    WHEN unique_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'uq_app_user_email' THEN
            RAISE EXCEPTION 'FAIL: ожидалось uq_app_user_email, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: chk_app_user_email | Ожидается: SQLSTATE 23514 (check_violation), constraint chk_app_user_email
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO app_user (email, full_name, role)
    VALUES ('invalid-email-without-at', 'Тест Email', 'member');
    RAISE EXCEPTION 'FAIL: ожидалось нарушение chk_app_user_email';
EXCEPTION
    WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'chk_app_user_email' THEN
            RAISE EXCEPTION 'FAIL: ожидалось chk_app_user_email, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: chk_app_user_full_name | Ожидается: SQLSTATE 23514 (check_violation), constraint chk_app_user_full_name
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO app_user (email, full_name, role)
    VALUES ('blank.name@coworking.ru', '   ', 'member');
    RAISE EXCEPTION 'FAIL: ожидалось нарушение chk_app_user_full_name';
EXCEPTION
    WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'chk_app_user_full_name' THEN
            RAISE EXCEPTION 'FAIL: ожидалось chk_app_user_full_name, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: chk_app_user_role | Ожидается: SQLSTATE 23514 (check_violation), constraint chk_app_user_role
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO app_user (email, full_name, role)
    VALUES ('bad.role@coworking.ru', 'Тест Роли', 'superadmin');
    RAISE EXCEPTION 'FAIL: ожидалось нарушение chk_app_user_role';
EXCEPTION
    WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'chk_app_user_role' THEN
            RAISE EXCEPTION 'FAIL: ожидалось chk_app_user_role, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: NOT NULL app_user.email | Ожидается: SQLSTATE 23502 (not_null_violation), table app_user, column email
DO $$
DECLARE
    v_table  TEXT;
    v_column TEXT;
BEGIN
    INSERT INTO app_user (email, full_name, role)
    VALUES (NULL, 'Без Почты', 'member');
    RAISE EXCEPTION 'FAIL: ожидалось нарушение NOT NULL app_user.email';
EXCEPTION
    WHEN not_null_violation THEN
        GET STACKED DIAGNOSTICS v_table = TABLE_NAME, v_column = COLUMN_NAME;
        IF v_table <> 'app_user' OR v_column <> 'email' THEN
            RAISE EXCEPTION 'FAIL: ожидалось app_user.email, получено %.%', v_table, v_column;
        END IF;
        RAISE NOTICE 'PASS [NOT NULL %.%] -> %', v_table, v_column, SQLERRM;
END $$;

-- -----------------------------------------------------------------------------
-- 3.2 Таблица user_phone
-- -----------------------------------------------------------------------------

-- Тест: pk_user_phone | Ожидается: SQLSTATE 23505 (unique_violation), constraint pk_user_phone
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO user_phone (user_id, phone, is_primary)
    VALUES ((SELECT user_id FROM app_user WHERE email = 'ivan.petrov@coworking.ru'), '+79111234567', false);
    RAISE EXCEPTION 'FAIL: ожидалось нарушение pk_user_phone';
EXCEPTION
    WHEN unique_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'pk_user_phone' THEN
            RAISE EXCEPTION 'FAIL: ожидалось pk_user_phone, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: fk_user_phone_user | Ожидается: SQLSTATE 23503 (foreign_key_violation), constraint fk_user_phone_user
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO user_phone (user_id, phone, is_primary)
    VALUES (999999, '+79110000099', false);
    RAISE EXCEPTION 'FAIL: ожидалось нарушение fk_user_phone_user';
EXCEPTION
    WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'fk_user_phone_user' THEN
            RAISE EXCEPTION 'FAIL: ожидалось fk_user_phone_user, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: chk_user_phone_format | Ожидается: SQLSTATE 23514 (check_violation), constraint chk_user_phone_format
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO user_phone (user_id, phone, is_primary)
    VALUES ((SELECT user_id FROM app_user WHERE email = 'ivan.petrov@coworking.ru'), '8-911-123-45-67', false);
    RAISE EXCEPTION 'FAIL: ожидалось нарушение chk_user_phone_format';
EXCEPTION
    WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'chk_user_phone_format' THEN
            RAISE EXCEPTION 'FAIL: ожидалось chk_user_phone_format, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: uq_user_phone_primary (частичный уникальный индекс) | Ожидается: SQLSTATE 23505 (unique_violation), uq_user_phone_primary
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO user_phone (user_id, phone, is_primary)
    VALUES ((SELECT user_id FROM app_user WHERE email = 'ivan.petrov@coworking.ru'), '+79119998877', true);
    RAISE EXCEPTION 'FAIL: ожидалось нарушение uq_user_phone_primary';
EXCEPTION
    WHEN unique_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'uq_user_phone_primary' THEN
            RAISE EXCEPTION 'FAIL: ожидалось uq_user_phone_primary, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: NOT NULL user_phone.phone | Ожидается: SQLSTATE 23502 (not_null_violation), table user_phone, column phone
DO $$
DECLARE
    v_table  TEXT;
    v_column TEXT;
BEGIN
    INSERT INTO user_phone (user_id, phone, is_primary)
    VALUES ((SELECT user_id FROM app_user WHERE email = 'ivan.petrov@coworking.ru'), NULL, false);
    RAISE EXCEPTION 'FAIL: ожидалось нарушение NOT NULL user_phone.phone';
EXCEPTION
    WHEN not_null_violation THEN
        GET STACKED DIAGNOSTICS v_table = TABLE_NAME, v_column = COLUMN_NAME;
        IF v_table <> 'user_phone' OR v_column <> 'phone' THEN
            RAISE EXCEPTION 'FAIL: ожидалось user_phone.phone, получено %.%', v_table, v_column;
        END IF;
        RAISE NOTICE 'PASS [NOT NULL %.%] -> %', v_table, v_column, SQLERRM;
END $$;

-- -----------------------------------------------------------------------------
-- 3.3 Таблица space
-- -----------------------------------------------------------------------------

-- Тест: pk_space | Ожидается: SQLSTATE 23505 (unique_violation), constraint pk_space
DO $$
DECLARE
    v_existing_id BIGINT;
    v_constraint  TEXT;
BEGIN
    SELECT space_id INTO v_existing_id FROM space WHERE code = 'BR-SPB-01';
    INSERT INTO space (space_id, code, name, space_type, is_bookable, capacity)
    VALUES (v_existing_id, 'DUP-PK-SPACE', 'Дубль PK', 'branch', false, NULL);
    RAISE EXCEPTION 'FAIL: ожидалось нарушение pk_space';
EXCEPTION
    WHEN unique_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'pk_space' THEN
            RAISE EXCEPTION 'FAIL: ожидалось pk_space, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: fk_space_parent (вставка несуществующего родителя) | Ожидается: SQLSTATE 23503 (foreign_key_violation), fk_space_parent
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO space (parent_space_id, code, name, space_type, is_bookable, capacity)
    VALUES (999999, 'ZN-ORPHAN', 'Зона без филиала', 'zone', false, NULL);
    RAISE EXCEPTION 'FAIL: ожидалось нарушение fk_space_parent';
EXCEPTION
    WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'fk_space_parent' THEN
            RAISE EXCEPTION 'FAIL: ожидалось fk_space_parent, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: fk_space_parent (ON DELETE RESTRICT) | Ожидается: SQLSTATE 23503 (foreign_key_violation), fk_space_parent
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    DELETE FROM space WHERE code = 'BR-SPB-01';
    RAISE EXCEPTION 'FAIL: ожидалось нарушение fk_space_parent (ON DELETE RESTRICT)';
EXCEPTION
    WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'fk_space_parent' THEN
            RAISE EXCEPTION 'FAIL: ожидалось fk_space_parent, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [% ON DELETE RESTRICT] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: uq_space_code | Ожидается: SQLSTATE 23505 (unique_violation), constraint uq_space_code
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO space (code, name, space_type, is_bookable, capacity)
    VALUES ('MR-201', 'Дубль кода', 'meeting_room', true, 4);
    RAISE EXCEPTION 'FAIL: ожидалось нарушение uq_space_code';
EXCEPTION
    WHEN unique_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'uq_space_code' THEN
            RAISE EXCEPTION 'FAIL: ожидалось uq_space_code, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: chk_space_code | Ожидается: SQLSTATE 23514 (check_violation), constraint chk_space_code
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO space (code, name, space_type, is_bookable, capacity)
    VALUES ('   ', 'Пустой код', 'desk', true, 1);
    RAISE EXCEPTION 'FAIL: ожидалось нарушение chk_space_code';
EXCEPTION
    WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'chk_space_code' THEN
            RAISE EXCEPTION 'FAIL: ожидалось chk_space_code, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: chk_space_name | Ожидается: SQLSTATE 23514 (check_violation), constraint chk_space_name
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO space (code, name, space_type, is_bookable, capacity)
    VALUES ('DS-BAD-NAME', '   ', 'desk', true, 1);
    RAISE EXCEPTION 'FAIL: ожидалось нарушение chk_space_name';
EXCEPTION
    WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'chk_space_name' THEN
            RAISE EXCEPTION 'FAIL: ожидалось chk_space_name, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: chk_space_type | Ожидается: SQLSTATE 23514 (check_violation), constraint chk_space_type
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO space (code, name, space_type, is_bookable, capacity)
    VALUES ('WH-001', 'Склад', 'warehouse', false, NULL);
    RAISE EXCEPTION 'FAIL: ожидалось нарушение chk_space_type';
EXCEPTION
    WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'chk_space_type' THEN
            RAISE EXCEPTION 'FAIL: ожидалось chk_space_type, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: chk_space_capacity | Ожидается: SQLSTATE 23514 (check_violation), constraint chk_space_capacity
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO space (code, name, space_type, is_bookable, capacity)
    VALUES ('DS-ZERO-CAP', 'Место с 0 мест', 'desk', true, 0);
    RAISE EXCEPTION 'FAIL: ожидалось нарушение chk_space_capacity';
EXCEPTION
    WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'chk_space_capacity' THEN
            RAISE EXCEPTION 'FAIL: ожидалось chk_space_capacity, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: chk_space_hourly_rate | Ожидается: SQLSTATE 23514 (check_violation), constraint chk_space_hourly_rate
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO space (code, name, space_type, is_bookable, capacity, hourly_rate)
    VALUES ('DS-NEG-RATE', 'Отрицательный тариф', 'desk', true, 1, -100.00);
    RAISE EXCEPTION 'FAIL: ожидалось нарушение chk_space_hourly_rate';
EXCEPTION
    WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'chk_space_hourly_rate' THEN
            RAISE EXCEPTION 'FAIL: ожидалось chk_space_hourly_rate, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: chk_space_status | Ожидается: SQLSTATE 23514 (check_violation), constraint chk_space_status
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO space (code, name, space_type, is_bookable, capacity, status)
    VALUES ('DS-BAD-ST', 'Неверный статус', 'desk', true, 1, 'deleted');
    RAISE EXCEPTION 'FAIL: ожидалось нарушение chk_space_status';
EXCEPTION
    WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'chk_space_status' THEN
            RAISE EXCEPTION 'FAIL: ожидалось chk_space_status, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: chk_space_not_self_parent | Ожидается: SQLSTATE 23514 (check_violation), constraint chk_space_not_self_parent
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    UPDATE space SET parent_space_id = space_id WHERE code = 'BR-SPB-01';
    RAISE EXCEPTION 'FAIL: ожидалось нарушение chk_space_not_self_parent';
EXCEPTION
    WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'chk_space_not_self_parent' THEN
            RAISE EXCEPTION 'FAIL: ожидалось chk_space_not_self_parent, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: chk_space_bookable_capacity | Ожидается: SQLSTATE 23514 (check_violation), constraint chk_space_bookable_capacity
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO space (code, name, space_type, is_bookable, capacity)
    VALUES ('MR-NO-CAP', 'Переговорная без вместимости', 'meeting_room', true, NULL);
    RAISE EXCEPTION 'FAIL: ожидалось нарушение chk_space_bookable_capacity';
EXCEPTION
    WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'chk_space_bookable_capacity' THEN
            RAISE EXCEPTION 'FAIL: ожидалось chk_space_bookable_capacity, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: NOT NULL space.name | Ожидается: SQLSTATE 23502 (not_null_violation), table space, column name
DO $$
DECLARE
    v_table  TEXT;
    v_column TEXT;
BEGIN
    INSERT INTO space (code, name, space_type, is_bookable, capacity)
    VALUES ('DS-NULL-NAME', NULL, 'desk', true, 1);
    RAISE EXCEPTION 'FAIL: ожидалось нарушение NOT NULL space.name';
EXCEPTION
    WHEN not_null_violation THEN
        GET STACKED DIAGNOSTICS v_table = TABLE_NAME, v_column = COLUMN_NAME;
        IF v_table <> 'space' OR v_column <> 'name' THEN
            RAISE EXCEPTION 'FAIL: ожидалось space.name, получено %.%', v_table, v_column;
        END IF;
        RAISE NOTICE 'PASS [NOT NULL %.%] -> %', v_table, v_column, SQLERRM;
END $$;

-- -----------------------------------------------------------------------------
-- 3.4 Таблица booking
-- -----------------------------------------------------------------------------

-- Тест: pk_booking | Ожидается: SQLSTATE 23505 (unique_violation), constraint pk_booking
DO $$
DECLARE
    v_existing_id BIGINT;
    v_constraint  TEXT;
BEGIN
    SELECT booking_id INTO v_existing_id FROM booking WHERE booking_code = 'BK-2026-0001';
    INSERT INTO booking (booking_id, booking_code, space_id, user_id, booking_period)
    VALUES (
        v_existing_id,
        'BK-2026-9001',
        (SELECT space_id FROM space WHERE code = 'DS-205'),
        (SELECT user_id FROM app_user WHERE email = 'ivan.petrov@coworking.ru'),
        tstzrange('2026-12-20 10:00+03', '2026-12-20 11:00+03', '[)')
    );
    RAISE EXCEPTION 'FAIL: ожидалось нарушение pk_booking';
EXCEPTION
    WHEN unique_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'pk_booking' THEN
            RAISE EXCEPTION 'FAIL: ожидалось pk_booking, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: uq_booking_code | Ожидается: SQLSTATE 23505 (unique_violation), constraint uq_booking_code
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO booking (booking_code, space_id, user_id, booking_period)
    VALUES (
        'BK-2026-0001',
        (SELECT space_id FROM space WHERE code = 'DS-205'),
        (SELECT user_id FROM app_user WHERE email = 'ivan.petrov@coworking.ru'),
        tstzrange('2026-12-20 10:00+03', '2026-12-20 11:00+03', '[)')
    );
    RAISE EXCEPTION 'FAIL: ожидалось нарушение uq_booking_code';
EXCEPTION
    WHEN unique_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'uq_booking_code' THEN
            RAISE EXCEPTION 'FAIL: ожидалось uq_booking_code, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: chk_booking_code | Ожидается: SQLSTATE 23514 (check_violation), constraint chk_booking_code
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO booking (booking_code, space_id, user_id, booking_period)
    VALUES (
        'BOOK-1',
        (SELECT space_id FROM space WHERE code = 'DS-205'),
        (SELECT user_id FROM app_user WHERE email = 'ivan.petrov@coworking.ru'),
        tstzrange('2026-12-20 10:00+03', '2026-12-20 11:00+03', '[)')
    );
    RAISE EXCEPTION 'FAIL: ожидалось нарушение chk_booking_code';
EXCEPTION
    WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'chk_booking_code' THEN
            RAISE EXCEPTION 'FAIL: ожидалось chk_booking_code, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: fk_booking_space (несуществующее пространство) | Ожидается: SQLSTATE 23503 (foreign_key_violation), fk_booking_space
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO booking (booking_code, space_id, user_id, booking_period)
    VALUES (
        'BK-2026-9002',
        999999,
        (SELECT user_id FROM app_user WHERE email = 'ivan.petrov@coworking.ru'),
        tstzrange('2026-12-20 10:00+03', '2026-12-20 11:00+03', '[)')
    );
    RAISE EXCEPTION 'FAIL: ожидалось нарушение fk_booking_space';
EXCEPTION
    WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'fk_booking_space' THEN
            RAISE EXCEPTION 'FAIL: ожидалось fk_booking_space, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: fk_booking_space (ON DELETE RESTRICT) | Ожидается: SQLSTATE 23503 (foreign_key_violation), fk_booking_space
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    DELETE FROM space WHERE code = 'MR-201';
    RAISE EXCEPTION 'FAIL: ожидалось нарушение fk_booking_space (ON DELETE RESTRICT)';
EXCEPTION
    WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'fk_booking_space' THEN
            RAISE EXCEPTION 'FAIL: ожидалось fk_booking_space, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [% ON DELETE RESTRICT] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: fk_booking_user (несуществующий пользователь) | Ожидается: SQLSTATE 23503 (foreign_key_violation), fk_booking_user
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO booking (booking_code, space_id, user_id, booking_period)
    VALUES (
        'BK-2026-9003',
        (SELECT space_id FROM space WHERE code = 'DS-205'),
        999999,
        tstzrange('2026-12-20 10:00+03', '2026-12-20 11:00+03', '[)')
    );
    RAISE EXCEPTION 'FAIL: ожидалось нарушение fk_booking_user';
EXCEPTION
    WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'fk_booking_user' THEN
            RAISE EXCEPTION 'FAIL: ожидалось fk_booking_user, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: fk_booking_user (ON DELETE RESTRICT) | Ожидается: SQLSTATE 23503 (foreign_key_violation), fk_booking_user
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    DELETE FROM app_user WHERE email = 'ivan.petrov@coworking.ru';
    RAISE EXCEPTION 'FAIL: ожидалось нарушение fk_booking_user (ON DELETE RESTRICT)';
EXCEPTION
    WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'fk_booking_user' THEN
            RAISE EXCEPTION 'FAIL: ожидалось fk_booking_user, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [% ON DELETE RESTRICT] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: fk_booking_checked_in_by (несуществующий сотрудник) | Ожидается: SQLSTATE 23503 (foreign_key_violation), fk_booking_checked_in_by
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO booking (booking_code, space_id, user_id, checked_in_by, booking_period)
    VALUES (
        'BK-2026-9004',
        (SELECT space_id FROM space WHERE code = 'DS-205'),
        (SELECT user_id FROM app_user WHERE email = 'ivan.petrov@coworking.ru'),
        999999,
        tstzrange('2026-12-20 10:00+03', '2026-12-20 11:00+03', '[)')
    );
    RAISE EXCEPTION 'FAIL: ожидалось нарушение fk_booking_checked_in_by';
EXCEPTION
    WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'fk_booking_checked_in_by' THEN
            RAISE EXCEPTION 'FAIL: ожидалось fk_booking_checked_in_by, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: chk_booking_guests_count | Ожидается: SQLSTATE 23514 (check_violation), constraint chk_booking_guests_count
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO booking (booking_code, space_id, user_id, booking_period, guests_count)
    VALUES (
        'BK-2026-9005',
        (SELECT space_id FROM space WHERE code = 'DS-205'),
        (SELECT user_id FROM app_user WHERE email = 'ivan.petrov@coworking.ru'),
        tstzrange('2026-12-20 10:00+03', '2026-12-20 11:00+03', '[)'),
        0
    );
    RAISE EXCEPTION 'FAIL: ожидалось нарушение chk_booking_guests_count';
EXCEPTION
    WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'chk_booking_guests_count' THEN
            RAISE EXCEPTION 'FAIL: ожидалось chk_booking_guests_count, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: chk_booking_status | Ожидается: SQLSTATE 23514 (check_violation), constraint chk_booking_status
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO booking (booking_code, space_id, user_id, booking_period, status)
    VALUES (
        'BK-2026-9006',
        (SELECT space_id FROM space WHERE code = 'DS-205'),
        (SELECT user_id FROM app_user WHERE email = 'ivan.petrov@coworking.ru'),
        tstzrange('2026-12-20 10:00+03', '2026-12-20 11:00+03', '[)'),
        'approved'
    );
    RAISE EXCEPTION 'FAIL: ожидалось нарушение chk_booking_status';
EXCEPTION
    WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'chk_booking_status' THEN
            RAISE EXCEPTION 'FAIL: ожидалось chk_booking_status, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: chk_booking_period_valid (пустой интервал [t, t)) | Ожидается: SQLSTATE 23514 (check_violation), chk_booking_period_valid
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO booking (booking_code, space_id, user_id, booking_period)
    VALUES (
        'BK-2026-9007',
        (SELECT space_id FROM space WHERE code = 'DS-205'),
        (SELECT user_id FROM app_user WHERE email = 'ivan.petrov@coworking.ru'),
        tstzrange('2026-12-20 10:00+03', '2026-12-20 10:00+03', '[)')
    );
    RAISE EXCEPTION 'FAIL: ожидалось нарушение chk_booking_period_valid (empty range)';
EXCEPTION
    WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'chk_booking_period_valid' THEN
            RAISE EXCEPTION 'FAIL: ожидалось chk_booking_period_valid, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [% empty] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: chk_booking_period_valid (закрытый интервал []) | Ожидается: SQLSTATE 23514 (check_violation), chk_booking_period_valid
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO booking (booking_code, space_id, user_id, booking_period)
    VALUES (
        'BK-2026-9008',
        (SELECT space_id FROM space WHERE code = 'DS-205'),
        (SELECT user_id FROM app_user WHERE email = 'ivan.petrov@coworking.ru'),
        tstzrange('2026-12-20 10:00+03', '2026-12-20 12:00+03', '[]')
    );
    RAISE EXCEPTION 'FAIL: ожидалось нарушение chk_booking_period_valid (closed range)';
EXCEPTION
    WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'chk_booking_period_valid' THEN
            RAISE EXCEPTION 'FAIL: ожидалось chk_booking_period_valid, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [% closed] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: chk_booking_period_valid (незакрытая верхняя граница) | Ожидается: SQLSTATE 23514 (check_violation), chk_booking_period_valid
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO booking (booking_code, space_id, user_id, booking_period)
    VALUES (
        'BK-2026-9009',
        (SELECT space_id FROM space WHERE code = 'DS-205'),
        (SELECT user_id FROM app_user WHERE email = 'ivan.petrov@coworking.ru'),
        tstzrange('2026-12-20 10:00+03', NULL, '[)')
    );
    RAISE EXCEPTION 'FAIL: ожидалось нарушение chk_booking_period_valid (unbounded range)';
EXCEPTION
    WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'chk_booking_period_valid' THEN
            RAISE EXCEPTION 'FAIL: ожидалось chk_booking_period_valid, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [% unbounded] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: excl_booking_no_overlap | Ожидается: SQLSTATE 23P01 (exclusion_violation), constraint excl_booking_no_overlap
-- Пересечение по MR-201 [11:00, 13:00) с активными бронями BK-2026-0001 [10:00, 12:00) и BK-2026-0002 [12:00, 14:00)
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO booking (booking_code, space_id, user_id, booking_period, status)
    VALUES (
        'BK-2026-9010',
        (SELECT space_id FROM space WHERE code = 'MR-201'),
        (SELECT user_id FROM app_user WHERE email = 'anna.smirnova@coworking.ru'),
        tstzrange('2026-12-10 11:00+03', '2026-12-10 13:00+03', '[)'),
        'confirmed'
    );
    RAISE EXCEPTION 'FAIL: ожидалось нарушение excl_booking_no_overlap';
EXCEPTION
    WHEN exclusion_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'excl_booking_no_overlap' THEN
            RAISE EXCEPTION 'FAIL: ожидалось excl_booking_no_overlap, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: NOT NULL booking.booking_period | Ожидается: SQLSTATE 23502 (not_null_violation), table booking, column booking_period
DO $$
DECLARE
    v_table  TEXT;
    v_column TEXT;
BEGIN
    INSERT INTO booking (booking_code, space_id, user_id, booking_period)
    VALUES (
        'BK-2026-9011',
        (SELECT space_id FROM space WHERE code = 'DS-205'),
        (SELECT user_id FROM app_user WHERE email = 'ivan.petrov@coworking.ru'),
        NULL
    );
    RAISE EXCEPTION 'FAIL: ожидалось нарушение NOT NULL booking.booking_period';
EXCEPTION
    WHEN not_null_violation THEN
        GET STACKED DIAGNOSTICS v_table = TABLE_NAME, v_column = COLUMN_NAME;
        IF v_table <> 'booking' OR v_column <> 'booking_period' THEN
            RAISE EXCEPTION 'FAIL: ожидалось booking.booking_period, получено %.%', v_table, v_column;
        END IF;
        RAISE NOTICE 'PASS [NOT NULL %.%] -> %', v_table, v_column, SQLERRM;
END $$;

-- -----------------------------------------------------------------------------
-- 3.5 Таблица amenity
-- -----------------------------------------------------------------------------

-- Тест: pk_amenity | Ожидается: SQLSTATE 23505 (unique_violation), constraint pk_amenity
DO $$
DECLARE
    v_existing_id BIGINT;
    v_constraint  TEXT;
BEGIN
    SELECT amenity_id INTO v_existing_id FROM amenity WHERE sku = 'PROJ-HD';
    INSERT INTO amenity (amenity_id, sku, name, unit_price)
    VALUES (v_existing_id, 'SKU-PK-DUP', 'Дубль PK услуги', 100.00);
    RAISE EXCEPTION 'FAIL: ожидалось нарушение pk_amenity';
EXCEPTION
    WHEN unique_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'pk_amenity' THEN
            RAISE EXCEPTION 'FAIL: ожидалось pk_amenity, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: uq_amenity_sku | Ожидается: SQLSTATE 23505 (unique_violation), constraint uq_amenity_sku
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO amenity (sku, name, unit_price)
    VALUES ('PROJ-HD', 'Другой проектор', 600.00);
    RAISE EXCEPTION 'FAIL: ожидалось нарушение uq_amenity_sku';
EXCEPTION
    WHEN unique_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'uq_amenity_sku' THEN
            RAISE EXCEPTION 'FAIL: ожидалось uq_amenity_sku, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: chk_amenity_sku | Ожидается: SQLSTATE 23514 (check_violation), constraint chk_amenity_sku
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO amenity (sku, name, unit_price)
    VALUES ('   ', 'Услуга без артикула', 100.00);
    RAISE EXCEPTION 'FAIL: ожидалось нарушение chk_amenity_sku';
EXCEPTION
    WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'chk_amenity_sku' THEN
            RAISE EXCEPTION 'FAIL: ожидалось chk_amenity_sku, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: chk_amenity_name | Ожидается: SQLSTATE 23514 (check_violation), constraint chk_amenity_name
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO amenity (sku, name, unit_price)
    VALUES ('SKU-NO-NAME', '  ', 100.00);
    RAISE EXCEPTION 'FAIL: ожидалось нарушение chk_amenity_name';
EXCEPTION
    WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'chk_amenity_name' THEN
            RAISE EXCEPTION 'FAIL: ожидалось chk_amenity_name, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: chk_amenity_unit_price | Ожидается: SQLSTATE 23514 (check_violation), constraint chk_amenity_unit_price
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO amenity (sku, name, unit_price)
    VALUES ('SKU-NEG-PRICE', 'Услуга с отрицательной ценой', -10.00);
    RAISE EXCEPTION 'FAIL: ожидалось нарушение chk_amenity_unit_price';
EXCEPTION
    WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'chk_amenity_unit_price' THEN
            RAISE EXCEPTION 'FAIL: ожидалось chk_amenity_unit_price, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: NOT NULL amenity.unit_price | Ожидается: SQLSTATE 23502 (not_null_violation), table amenity, column unit_price
DO $$
DECLARE
    v_table  TEXT;
    v_column TEXT;
BEGIN
    INSERT INTO amenity (sku, name, unit_price)
    VALUES ('SKU-NULL-PRICE', 'Без цены', NULL);
    RAISE EXCEPTION 'FAIL: ожидалось нарушение NOT NULL amenity.unit_price';
EXCEPTION
    WHEN not_null_violation THEN
        GET STACKED DIAGNOSTICS v_table = TABLE_NAME, v_column = COLUMN_NAME;
        IF v_table <> 'amenity' OR v_column <> 'unit_price' THEN
            RAISE EXCEPTION 'FAIL: ожидалось amenity.unit_price, получено %.%', v_table, v_column;
        END IF;
        RAISE NOTICE 'PASS [NOT NULL %.%] -> %', v_table, v_column, SQLERRM;
END $$;

-- -----------------------------------------------------------------------------
-- 3.6 Таблица booking_amenity
-- -----------------------------------------------------------------------------

-- Тест: pk_booking_amenity | Ожидается: SQLSTATE 23505 (unique_violation), constraint pk_booking_amenity
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO booking_amenity (booking_id, amenity_id, quantity, unit_price_at_booking)
    VALUES (
        (SELECT booking_id FROM booking WHERE booking_code = 'BK-2026-0001'),
        (SELECT amenity_id FROM amenity WHERE sku = 'PROJ-HD'),
        2,
        500.00
    );
    RAISE EXCEPTION 'FAIL: ожидалось нарушение pk_booking_amenity';
EXCEPTION
    WHEN unique_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'pk_booking_amenity' THEN
            RAISE EXCEPTION 'FAIL: ожидалось pk_booking_amenity, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: fk_booking_amenity_booking | Ожидается: SQLSTATE 23503 (foreign_key_violation), fk_booking_amenity_booking
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO booking_amenity (booking_id, amenity_id, quantity, unit_price_at_booking)
    VALUES (999999, (SELECT amenity_id FROM amenity WHERE sku = 'PROJ-HD'), 1, 500.00);
    RAISE EXCEPTION 'FAIL: ожидалось нарушение fk_booking_amenity_booking';
EXCEPTION
    WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'fk_booking_amenity_booking' THEN
            RAISE EXCEPTION 'FAIL: ожидалось fk_booking_amenity_booking, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: fk_booking_amenity_amenity (несуществующая услуга) | Ожидается: SQLSTATE 23503 (foreign_key_violation), fk_booking_amenity_amenity
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO booking_amenity (booking_id, amenity_id, quantity, unit_price_at_booking)
    VALUES ((SELECT booking_id FROM booking WHERE booking_code = 'BK-2026-0002'), 999999, 1, 500.00);
    RAISE EXCEPTION 'FAIL: ожидалось нарушение fk_booking_amenity_amenity';
EXCEPTION
    WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'fk_booking_amenity_amenity' THEN
            RAISE EXCEPTION 'FAIL: ожидалось fk_booking_amenity_amenity, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: fk_booking_amenity_amenity (ON DELETE RESTRICT) | Ожидается: SQLSTATE 23503 (foreign_key_violation), fk_booking_amenity_amenity
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    DELETE FROM amenity WHERE sku = 'PROJ-HD';
    RAISE EXCEPTION 'FAIL: ожидалось нарушение fk_booking_amenity_amenity (ON DELETE RESTRICT)';
EXCEPTION
    WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'fk_booking_amenity_amenity' THEN
            RAISE EXCEPTION 'FAIL: ожидалось fk_booking_amenity_amenity, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [% ON DELETE RESTRICT] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: chk_booking_amenity_quantity | Ожидается: SQLSTATE 23514 (check_violation), chk_booking_amenity_quantity
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO booking_amenity (booking_id, amenity_id, quantity, unit_price_at_booking)
    VALUES (
        (SELECT booking_id FROM booking WHERE booking_code = 'BK-2026-0002'),
        (SELECT amenity_id FROM amenity WHERE sku = 'PROJ-HD'),
        0,
        500.00
    );
    RAISE EXCEPTION 'FAIL: ожидалось нарушение chk_booking_amenity_quantity';
EXCEPTION
    WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'chk_booking_amenity_quantity' THEN
            RAISE EXCEPTION 'FAIL: ожидалось chk_booking_amenity_quantity, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: chk_booking_amenity_price | Ожидается: SQLSTATE 23514 (check_violation), chk_booking_amenity_price
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO booking_amenity (booking_id, amenity_id, quantity, unit_price_at_booking)
    VALUES (
        (SELECT booking_id FROM booking WHERE booking_code = 'BK-2026-0002'),
        (SELECT amenity_id FROM amenity WHERE sku = 'PROJ-HD'),
        1,
        -1.00
    );
    RAISE EXCEPTION 'FAIL: ожидалось нарушение chk_booking_amenity_price';
EXCEPTION
    WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'chk_booking_amenity_price' THEN
            RAISE EXCEPTION 'FAIL: ожидалось chk_booking_amenity_price, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: NOT NULL booking_amenity.unit_price_at_booking | Ожидается: SQLSTATE 23502 (not_null_violation)
DO $$
DECLARE
    v_table  TEXT;
    v_column TEXT;
BEGIN
    INSERT INTO booking_amenity (booking_id, amenity_id, quantity, unit_price_at_booking)
    VALUES (
        (SELECT booking_id FROM booking WHERE booking_code = 'BK-2026-0002'),
        (SELECT amenity_id FROM amenity WHERE sku = 'PROJ-HD'),
        1,
        NULL
    );
    RAISE EXCEPTION 'FAIL: ожидалось нарушение NOT NULL booking_amenity.unit_price_at_booking';
EXCEPTION
    WHEN not_null_violation THEN
        GET STACKED DIAGNOSTICS v_table = TABLE_NAME, v_column = COLUMN_NAME;
        IF v_table <> 'booking_amenity' OR v_column <> 'unit_price_at_booking' THEN
            RAISE EXCEPTION 'FAIL: ожидалось booking_amenity.unit_price_at_booking, получено %.%', v_table, v_column;
        END IF;
        RAISE NOTICE 'PASS [NOT NULL %.%] -> %', v_table, v_column, SQLERRM;
END $$;

-- -----------------------------------------------------------------------------
-- 3.7 Таблица payment
-- -----------------------------------------------------------------------------

-- Тест: pk_payment | Ожидается: SQLSTATE 23505 (unique_violation), constraint pk_payment
DO $$
DECLARE
    v_existing_id BIGINT;
    v_constraint  TEXT;
BEGIN
    SELECT payment_id INTO v_existing_id FROM payment WHERE external_tx_id = 'TX-2026-9001';
    INSERT INTO payment (payment_id, external_tx_id, booking_id, amount)
    VALUES (
        v_existing_id,
        'TX-NEG-PK',
        (SELECT booking_id FROM booking WHERE booking_code = 'BK-2026-0004'),
        1000.00
    );
    RAISE EXCEPTION 'FAIL: ожидалось нарушение pk_payment';
EXCEPTION
    WHEN unique_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'pk_payment' THEN
            RAISE EXCEPTION 'FAIL: ожидалось pk_payment, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: uq_payment_external_tx | Ожидается: SQLSTATE 23505 (unique_violation), constraint uq_payment_external_tx
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO payment (external_tx_id, booking_id, amount)
    VALUES (
        'TX-2026-9001',
        (SELECT booking_id FROM booking WHERE booking_code = 'BK-2026-0004'),
        1000.00
    );
    RAISE EXCEPTION 'FAIL: ожидалось нарушение uq_payment_external_tx';
EXCEPTION
    WHEN unique_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'uq_payment_external_tx' THEN
            RAISE EXCEPTION 'FAIL: ожидалось uq_payment_external_tx, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: chk_payment_external_tx | Ожидается: SQLSTATE 23514 (check_violation), constraint chk_payment_external_tx
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO payment (external_tx_id, booking_id, amount)
    VALUES (
        '   ',
        (SELECT booking_id FROM booking WHERE booking_code = 'BK-2026-0004'),
        1000.00
    );
    RAISE EXCEPTION 'FAIL: ожидалось нарушение chk_payment_external_tx';
EXCEPTION
    WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'chk_payment_external_tx' THEN
            RAISE EXCEPTION 'FAIL: ожидалось chk_payment_external_tx, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: fk_payment_booking (несуществующая бронь) | Ожидается: SQLSTATE 23503 (foreign_key_violation), fk_payment_booking
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO payment (external_tx_id, booking_id, amount)
    VALUES ('TX-NEG-FK', 999999, 1000.00);
    RAISE EXCEPTION 'FAIL: ожидалось нарушение fk_payment_booking';
EXCEPTION
    WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'fk_payment_booking' THEN
            RAISE EXCEPTION 'FAIL: ожидалось fk_payment_booking, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: fk_payment_booking (ON DELETE RESTRICT) | Ожидается: SQLSTATE 23503 (foreign_key_violation), fk_payment_booking
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    DELETE FROM booking WHERE booking_code = 'BK-2026-0002';
    RAISE EXCEPTION 'FAIL: ожидалось нарушение fk_payment_booking (ON DELETE RESTRICT)';
EXCEPTION
    WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'fk_payment_booking' THEN
            RAISE EXCEPTION 'FAIL: ожидалось fk_payment_booking, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [% ON DELETE RESTRICT] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: chk_payment_amount | Ожидается: SQLSTATE 23514 (check_violation), constraint chk_payment_amount
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO payment (external_tx_id, booking_id, amount)
    VALUES (
        'TX-NEG-AMOUNT',
        (SELECT booking_id FROM booking WHERE booking_code = 'BK-2026-0004'),
        0.00
    );
    RAISE EXCEPTION 'FAIL: ожидалось нарушение chk_payment_amount';
EXCEPTION
    WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'chk_payment_amount' THEN
            RAISE EXCEPTION 'FAIL: ожидалось chk_payment_amount, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: chk_payment_currency | Ожидается: SQLSTATE 23514 (check_violation), constraint chk_payment_currency
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO payment (external_tx_id, booking_id, amount, currency)
    VALUES (
        'TX-NEG-CURR',
        (SELECT booking_id FROM booking WHERE booking_code = 'BK-2026-0004'),
        1000.00,
        'GBP'
    );
    RAISE EXCEPTION 'FAIL: ожидалось нарушение chk_payment_currency';
EXCEPTION
    WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'chk_payment_currency' THEN
            RAISE EXCEPTION 'FAIL: ожидалось chk_payment_currency, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: chk_payment_status | Ожидается: SQLSTATE 23514 (check_violation), constraint chk_payment_status
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO payment (external_tx_id, booking_id, amount, status)
    VALUES (
        'TX-NEG-STATUS',
        (SELECT booking_id FROM booking WHERE booking_code = 'BK-2026-0004'),
        1000.00,
        'cancelled'
    );
    RAISE EXCEPTION 'FAIL: ожидалось нарушение chk_payment_status';
EXCEPTION
    WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'chk_payment_status' THEN
            RAISE EXCEPTION 'FAIL: ожидалось chk_payment_status, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: chk_payment_paid_at_consistency | Ожидается: SQLSTATE 23514 (check_violation), chk_payment_paid_at_consistency
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO payment (external_tx_id, booking_id, amount, status, paid_at)
    VALUES (
        'TX-NEG-PAIDAT',
        (SELECT booking_id FROM booking WHERE booking_code = 'BK-2026-0004'),
        1000.00,
        'paid',
        NULL
    );
    RAISE EXCEPTION 'FAIL: ожидалось нарушение chk_payment_paid_at_consistency';
EXCEPTION
    WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'chk_payment_paid_at_consistency' THEN
            RAISE EXCEPTION 'FAIL: ожидалось chk_payment_paid_at_consistency, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: NOT NULL payment.amount | Ожидается: SQLSTATE 23502 (not_null_violation), table payment, column amount
DO $$
DECLARE
    v_table  TEXT;
    v_column TEXT;
BEGIN
    INSERT INTO payment (external_tx_id, booking_id, amount)
    VALUES (
        'TX-NEG-NULLAMT',
        (SELECT booking_id FROM booking WHERE booking_code = 'BK-2026-0004'),
        NULL
    );
    RAISE EXCEPTION 'FAIL: ожидалось нарушение NOT NULL payment.amount';
EXCEPTION
    WHEN not_null_violation THEN
        GET STACKED DIAGNOSTICS v_table = TABLE_NAME, v_column = COLUMN_NAME;
        IF v_table <> 'payment' OR v_column <> 'amount' THEN
            RAISE EXCEPTION 'FAIL: ожидалось payment.amount, получено %.%', v_table, v_column;
        END IF;
        RAISE NOTICE 'PASS [NOT NULL %.%] -> %', v_table, v_column, SQLERRM;
END $$;

-- -----------------------------------------------------------------------------
-- 3.8 Таблица payment_item
-- -----------------------------------------------------------------------------

-- Тест: pk_payment_item | Ожидается: SQLSTATE 23505 (unique_violation), constraint pk_payment_item
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO payment_item (payment_id, item_no, description, quantity, line_amount)
    VALUES (
        (SELECT payment_id FROM payment WHERE external_tx_id = 'TX-2026-9001'),
        1,
        'Дубль строки чека',
        1,
        100.00
    );
    RAISE EXCEPTION 'FAIL: ожидалось нарушение pk_payment_item';
EXCEPTION
    WHEN unique_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'pk_payment_item' THEN
            RAISE EXCEPTION 'FAIL: ожидалось pk_payment_item, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: fk_payment_item_payment | Ожидается: SQLSTATE 23503 (foreign_key_violation), constraint fk_payment_item_payment
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO payment_item (payment_id, item_no, description, quantity, line_amount)
    VALUES (999999, 1, 'Позиция без платежа', 1, 100.00);
    RAISE EXCEPTION 'FAIL: ожидалось нарушение fk_payment_item_payment';
EXCEPTION
    WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'fk_payment_item_payment' THEN
            RAISE EXCEPTION 'FAIL: ожидалось fk_payment_item_payment, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: chk_payment_item_no | Ожидается: SQLSTATE 23514 (check_violation), constraint chk_payment_item_no
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO payment_item (payment_id, item_no, description, quantity, line_amount)
    VALUES (
        (SELECT payment_id FROM payment WHERE external_tx_id = 'TX-2026-9001'),
        0,
        'Нулевой номер позиции',
        1,
        100.00
    );
    RAISE EXCEPTION 'FAIL: ожидалось нарушение chk_payment_item_no';
EXCEPTION
    WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'chk_payment_item_no' THEN
            RAISE EXCEPTION 'FAIL: ожидалось chk_payment_item_no, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: chk_payment_item_desc | Ожидается: SQLSTATE 23514 (check_violation), constraint chk_payment_item_desc
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO payment_item (payment_id, item_no, description, quantity, line_amount)
    VALUES (
        (SELECT payment_id FROM payment WHERE external_tx_id = 'TX-2026-9001'),
        10,
        '   ',
        1,
        100.00
    );
    RAISE EXCEPTION 'FAIL: ожидалось нарушение chk_payment_item_desc';
EXCEPTION
    WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'chk_payment_item_desc' THEN
            RAISE EXCEPTION 'FAIL: ожидалось chk_payment_item_desc, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: chk_payment_item_qty | Ожидается: SQLSTATE 23514 (check_violation), constraint chk_payment_item_qty
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO payment_item (payment_id, item_no, description, quantity, line_amount)
    VALUES (
        (SELECT payment_id FROM payment WHERE external_tx_id = 'TX-2026-9001'),
        11,
        'Нулевое количество',
        0,
        100.00
    );
    RAISE EXCEPTION 'FAIL: ожидалось нарушение chk_payment_item_qty';
EXCEPTION
    WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'chk_payment_item_qty' THEN
            RAISE EXCEPTION 'FAIL: ожидалось chk_payment_item_qty, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: chk_payment_item_amount | Ожидается: SQLSTATE 23514 (check_violation), constraint chk_payment_item_amount
DO $$
DECLARE
    v_constraint TEXT;
BEGIN
    INSERT INTO payment_item (payment_id, item_no, description, quantity, line_amount)
    VALUES (
        (SELECT payment_id FROM payment WHERE external_tx_id = 'TX-2026-9001'),
        12,
        'Отрицательная сумма позиции',
        1,
        -50.00
    );
    RAISE EXCEPTION 'FAIL: ожидалось нарушение chk_payment_item_amount';
EXCEPTION
    WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        IF v_constraint <> 'chk_payment_item_amount' THEN
            RAISE EXCEPTION 'FAIL: ожидалось chk_payment_item_amount, получено %', v_constraint;
        END IF;
        RAISE NOTICE 'PASS [%] -> %', v_constraint, SQLERRM;
END $$;

-- Тест: NOT NULL payment_item.description | Ожидается: SQLSTATE 23502 (not_null_violation), table payment_item, column description
DO $$
DECLARE
    v_table  TEXT;
    v_column TEXT;
BEGIN
    INSERT INTO payment_item (payment_id, item_no, description, quantity, line_amount)
    VALUES (
        (SELECT payment_id FROM payment WHERE external_tx_id = 'TX-2026-9001'),
        13,
        NULL,
        1,
        100.00
    );
    RAISE EXCEPTION 'FAIL: ожидалось нарушение NOT NULL payment_item.description';
EXCEPTION
    WHEN not_null_violation THEN
        GET STACKED DIAGNOSTICS v_table = TABLE_NAME, v_column = COLUMN_NAME;
        IF v_table <> 'payment_item' OR v_column <> 'description' THEN
            RAISE EXCEPTION 'FAIL: ожидалось payment_item.description, получено %.%', v_table, v_column;
        END IF;
        RAISE NOTICE 'PASS [NOT NULL %.%] -> %', v_table, v_column, SQLERRM;
END $$;

-- Итоговая контрольная выборка количества записей после всех тестов
SELECT 'app_user'        AS table_name, count(*) AS row_count FROM app_user
UNION ALL SELECT 'user_phone',      count(*) FROM user_phone
UNION ALL SELECT 'space',           count(*) FROM space
UNION ALL SELECT 'booking',         count(*) FROM booking
UNION ALL SELECT 'amenity',         count(*) FROM amenity
UNION ALL SELECT 'booking_amenity', count(*) FROM booking_amenity
UNION ALL SELECT 'payment',         count(*) FROM payment
UNION ALL SELECT 'payment_item',    count(*) FROM payment_item;
