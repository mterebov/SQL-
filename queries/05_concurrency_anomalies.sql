-- =============================================================================
-- Практика 5, Часть 1. Воспроизведение аномалий конкурентного доступа
-- Проект: «Coworking Hub» (PostgreSQL 16)
-- =============================================================================
--
-- Как запускать:
--   Откройте два терминала и подключитесь к контейнеру course_db:
--     Терминал 1 (Сессия T1): docker compose exec db psql -U app -d coworking
--     Терминал 2 (Сессия T2): docker compose exec db psql -U app -d coworking
--
--   Выполняйте шаги строго в указанном порядке (Шаг 1 -> Шаг 2 -> ...),
--   переключаясь между терминалами T1 и T2.
--
-- Исходное состояние БД (после schema.sql + queries/02_constraints.sql):
--   space_id = 4 (MR-201, hourly_rate = 1800.00, status = 'active')
--   space_id = 5 (DS-205, hourly_rate = 400.00,  status = 'active')
--   booking для space_id = 4: 4 строки (BK-2026-0001 .. BK-2026-0004)
--   app_user с ролями staff/admin и is_active = true:
--     user_id = 3 (elena.kuznetsova@coworking.ru, staff)
--     user_id = 4 (admin@coworking.ru, admin)
-- =============================================================================


-- =============================================================================
-- СПРАВКА: Почему Dirty Read (грязное чтение) невозможен в PostgreSQL
-- =============================================================================
-- В стандарте SQL-92 уровень READ UNCOMMITTED допускает чтение незафиксированных
-- изменений (dirty read). В PostgreSQL синтаксис SET TRANSACTION ISOLATION LEVEL
-- READ UNCOMMITTED поддерживается для совместимости, но внутренне полностью
-- эквивалентен READ COMMITTED: движок MVCC никогда не показывает кортежи,
-- транзакция-создатель (xmin) которых не зафиксирована.
--
-- Быстрая проверка (Dirty Read НЕ воспроизводится даже в READ UNCOMMITTED):
--
-- [T1] Шаг 1:
--   BEGIN;
--   SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;
--   UPDATE space SET hourly_rate = 9999.00 WHERE space_id = 4;
--
-- [T2] Шаг 2:
--   BEGIN;
--   SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;
--   SELECT space_id, code, hourly_rate FROM space WHERE space_id = 4;
--   -- Результат: 1800.00 (незафиксированное 9999.00 НЕ видно).
--   COMMIT;
--
-- [T1] Шаг 3:
--   ROLLBACK;


-- =============================================================================
-- СЦЕНАРИЙ 1. NON-REPEATABLE READ (НЕПОВТОРЯЕМОЕ ЧТЕНИЕ)
-- =============================================================================
-- Суть: в пределах одной транзакции T1 два идентичных SELECT по одной и той же
-- строке (space_id = 4, MR-201) возвращают разные значения hourly_rate из-за
-- зафиксированного между ними UPDATE в транзакции T2.

-- -----------------------------------------------------------------------------
-- 1A. Уровень READ COMMITTED — аномалия ВОСПРОИЗВОДИТСЯ (1800.00 -> 2200.00)
-- -----------------------------------------------------------------------------

-- [T1] Шаг 1: открываем транзакцию и читаем тариф MR-201
BEGIN;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
SELECT space_id, code, hourly_rate FROM space WHERE space_id = 4;
-- Ожидается: 4 | MR-201 | 1800.00

-- [T2] Шаг 2: изменяем тариф MR-201 и фиксируем транзакцию
BEGIN;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
UPDATE space SET hourly_rate = 2200.00 WHERE space_id = 4;
COMMIT;

-- [T1] Шаг 3: повторяем тот же SELECT внутри ещё открытой транзакции T1
SELECT space_id, code, hourly_rate FROM space WHERE space_id = 4;
-- Ожидается: 4 | MR-201 | 2200.00 (значение изменилось -> Non-repeatable read!)
COMMIT;

-- [T1] Сброс исходного значения перед следующим тестом:
UPDATE space SET hourly_rate = 1800.00 WHERE space_id = 4;


-- -----------------------------------------------------------------------------
-- 1B. Уровень REPEATABLE READ — аномалия ИСЧЕЗАЕТ (1800.00 -> 1800.00)
-- -----------------------------------------------------------------------------

-- [T1] Шаг 1: открываем транзакцию REPEATABLE READ и фиксируем снимок первым SELECT
BEGIN;
SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;
SELECT space_id, code, hourly_rate FROM space WHERE space_id = 4;
-- Ожидается: 4 | MR-201 | 1800.00

-- [T2] Шаг 2: обновляем тариф и фиксируем
BEGIN;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
UPDATE space SET hourly_rate = 2200.00 WHERE space_id = 4;
COMMIT;

-- [T1] Шаг 3: повторяем SELECT — T1 продолжает читать свой снимок (MVCC snapshot)
SELECT space_id, code, hourly_rate FROM space WHERE space_id = 4;
-- Ожидается: 4 | MR-201 | 1800.00 (повторяемое чтение сохранено!)
COMMIT;

-- [T1] Проверка после COMMIT (новый снимок уже видит 2200.00) и сброс:
SELECT space_id, code, hourly_rate FROM space WHERE space_id = 4;
UPDATE space SET hourly_rate = 1800.00 WHERE space_id = 4;


-- =============================================================================
-- СЦЕНАРИЙ 2. PHANTOM READ (ФАНТОМНОЕ ЧТЕНИЕ)
-- =============================================================================
-- Суть: транзакция T1 дважды выполняет агрегатный запрос по условию
-- WHERE space_id = 4, а T2 между этими чтениями вставляет новую строку
-- (BK-2026-5001) и фиксирует транзакцию.

-- -----------------------------------------------------------------------------
-- 2A. Уровень READ COMMITTED — аномалия ВОСПРОИЗВОДИТСЯ (COUNT: 4 -> 5)
-- -----------------------------------------------------------------------------

-- [T1] Шаг 1: считаем бронирования комнаты MR-201 (space_id = 4)
BEGIN;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
SELECT COUNT(*) AS bookings_cnt FROM booking WHERE space_id = 4;
-- Ожидается: 4

-- [T2] Шаг 2: вставляем новую непересекающуюся бронь BK-2026-5001 и фиксируем
BEGIN;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
INSERT INTO booking (booking_code, space_id, user_id, booking_period, guests_count, status)
VALUES (
    'BK-2026-5001',
    4,
    1,
    tstzrange('2026-12-11 10:00+03', '2026-12-11 12:00+03', '[)'),
    2,
    'confirmed'
);
COMMIT;

-- [T1] Шаг 3: повторяем COUNT(*) в той же транзакции T1
SELECT COUNT(*) AS bookings_cnt FROM booking WHERE space_id = 4;
-- Ожидается: 5 (появилась фантомная строка BK-2026-5001 -> Phantom read!)
COMMIT;

-- [T1] Сброс тестовой брони:
DELETE FROM booking WHERE booking_code = 'BK-2026-5001';


-- -----------------------------------------------------------------------------
-- 2B. Уровень REPEATABLE READ — в PostgreSQL фантомы ИСЧЕЗАЮТ УЖЕ ЗДЕСЬ (4 -> 4)
-- -----------------------------------------------------------------------------
-- Важное отличие PostgreSQL от минимальных требований стандарта SQL-92:
-- стандарт допускает Phantom Read на REPEATABLE READ, но PostgreSQL реализует
-- REPEATABLE READ через Snapshot Isolation (MVCC), поэтому транзакция видит
-- только строки, зафиксированные до её первого оператора, и фантомы невозможны.

-- [T1] Шаг 1: фиксируем снимок на уровне REPEATABLE READ
BEGIN;
SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;
SELECT COUNT(*) AS bookings_cnt FROM booking WHERE space_id = 4;
-- Ожидается: 4

-- [T2] Шаг 2: вставляем новую бронь BK-2026-5001 и фиксируем
BEGIN;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
INSERT INTO booking (booking_code, space_id, user_id, booking_period, guests_count, status)
VALUES (
    'BK-2026-5001',
    4,
    1,
    tstzrange('2026-12-11 10:00+03', '2026-12-11 12:00+03', '[)'),
    2,
    'confirmed'
);
COMMIT;

-- [T1] Шаг 3: повторяем COUNT(*) — снимок не изменился
SELECT COUNT(*) AS bookings_cnt FROM booking WHERE space_id = 4;
-- Ожидается: 4 (фантомная строка НЕ видна!)
COMMIT;

-- [T1] Проверка после COMMIT (видит 5) и сброс:
SELECT COUNT(*) AS bookings_cnt FROM booking WHERE space_id = 4;
DELETE FROM booking WHERE booking_code = 'BK-2026-5001';


-- =============================================================================
-- СЦЕНАРИЙ 3. LOST UPDATE (ПОТЕРЯННОЕ ОБНОВЛЕНИЕ)
-- =============================================================================
-- Суть: классический паттерн приложения read-modify-write:
--   1) T1 читает hourly_rate = 1800.00, приложение вычисляет +200 -> 2000.00
--   2) T2 читает hourly_rate = 1800.00, приложение вычисляет +300 -> 2100.00
--   3) T1 записывает 2000.00 и коммитит
--   4) T2 записывает 2100.00 и коммитит -> повышение от T1 (+200) ПОТЕРЯНО!
--
-- Нюанс PostgreSQL: если вместо read-modify-write выполнить атомарный SQL
--   UPDATE space SET hourly_rate = hourly_rate + 200 WHERE space_id = 4;
--   UPDATE space SET hourly_rate = hourly_rate + 300 WHERE space_id = 4;
-- то на READ COMMITTED PostgreSQL заблокирует строку, дождётся коммита T1,
-- перечитает актуальную версию кортежа (механизм EvalPlanQual) и корректно
-- запишет 2300.00. Однако при расчёте нового значения в коде приложения
-- (read-modify-write) на READ COMMITTED аномалия Lost Update воспроизводится.

-- -----------------------------------------------------------------------------
-- 3A. Уровень READ COMMITTED — аномалия ВОСПРОИЗВОДИТСЯ (итог 2100 вместо 2300)
-- -----------------------------------------------------------------------------

-- [T1] Шаг 1: читаем текущий тариф (приложение запоминает 1800.00 и планирует +200 = 2000.00)
BEGIN;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
SELECT space_id, code, hourly_rate FROM space WHERE space_id = 4;
-- Ожидается: 1800.00

-- [T2] Шаг 2: читаем текущий тариф (приложение запоминает 1800.00 и планирует +300 = 2100.00)
BEGIN;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
SELECT space_id, code, hourly_rate FROM space WHERE space_id = 4;
-- Ожидается: 1800.00

-- [T1] Шаг 3: записываем вычисленное 2000.00 и фиксируем
UPDATE space SET hourly_rate = 2000.00 WHERE space_id = 4;
COMMIT;

-- [T2] Шаг 4: записываем вычисленное 2100.00 поверх коммита T1 и фиксируем
UPDATE space SET hourly_rate = 2100.00 WHERE space_id = 4;
COMMIT;

-- [T1] Проверка итога:
SELECT space_id, code, hourly_rate FROM space WHERE space_id = 4;
-- Ожидается: 2100.00 (вместо 2300.00 — изменение T1 на +200 ПОТЕРЯНО!)

-- [T1] Сброс:
UPDATE space SET hourly_rate = 1800.00 WHERE space_id = 4;


-- -----------------------------------------------------------------------------
-- 3B. Уровень REPEATABLE READ — аномалия ПРЕДОТВРАЩЕНА (SQLSTATE 40001)
-- -----------------------------------------------------------------------------

-- [T1] Шаг 1: читаем тариф (1800.00 -> планируем 2000.00)
BEGIN;
SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;
SELECT space_id, code, hourly_rate FROM space WHERE space_id = 4;

-- [T2] Шаг 2: читаем тариф (1800.00 -> планируем 2100.00)
BEGIN;
SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;
SELECT space_id, code, hourly_rate FROM space WHERE space_id = 4;

-- [T1] Шаг 3: записываем 2000.00 и фиксируем
UPDATE space SET hourly_rate = 2000.00 WHERE space_id = 4;
COMMIT;

-- [T2] Шаг 4: пытаемся записать 2100.00
UPDATE space SET hourly_rate = 2100.00 WHERE space_id = 4;
-- Ожидается ОШИБКА:
--   ERROR:  could not serialize access due to concurrent update
--   SQLSTATE: 40001 (serialization_failure)
ROLLBACK;

-- [T1] Проверка итога (обновление T1 сохранено, потерянного обновления нет) и сброс:
SELECT space_id, code, hourly_rate FROM space WHERE space_id = 4;
-- Ожидается: 2000.00
UPDATE space SET hourly_rate = 1800.00 WHERE space_id = 4;


-- -----------------------------------------------------------------------------
-- 3C. Уровень SERIALIZABLE — аномалия также ПРЕДОТВРАЩЕНА (SQLSTATE 40001)
-- -----------------------------------------------------------------------------

-- [T1] Шаг 1:
BEGIN;
SET TRANSACTION ISOLATION LEVEL SERIALIZABLE;
SELECT space_id, code, hourly_rate FROM space WHERE space_id = 4;

-- [T2] Шаг 2:
BEGIN;
SET TRANSACTION ISOLATION LEVEL SERIALIZABLE;
SELECT space_id, code, hourly_rate FROM space WHERE space_id = 4;

-- [T1] Шаг 3:
UPDATE space SET hourly_rate = 2000.00 WHERE space_id = 4;
COMMIT;

-- [T2] Шаг 4:
UPDATE space SET hourly_rate = 2100.00 WHERE space_id = 4;
-- Ожидается ОШИБКА:
--   ERROR:  could not serialize access due to concurrent update
--   SQLSTATE: 40001 (serialization_failure)
ROLLBACK;

-- [T1] Сброс:
UPDATE space SET hourly_rate = 1800.00 WHERE space_id = 4;


-- =============================================================================
-- СЦЕНАРИЙ 4 (БОНУС). WRITE SKEW (ПЕРЕКОС ЗАПИСИ)
-- =============================================================================
-- Зачем нужен SERIALIZABLE в PostgreSQL, если REPEATABLE READ уже устраняет
-- Non-repeatable read, Phantom read и Lost update?
-- Ответ: из-за аномалии Write Skew (перекос записи), когда две транзакции
-- читают пересекающееся множество строк (проверяя общий инвариант), а затем
-- обновляют РАЗНЫЕ строки. Snapshot Isolation (REPEATABLE READ) не видит
-- конфликта записи, т.к. изменяются разные кортежи.
--
-- Бизнес-инвариант «Coworking Hub»:
--   В системе всегда должен оставаться как минимум 1 активный сотрудник с ролью
--   'staff' или 'admin' (иначе некому управлять сменами и check-in).
--   Исходно активны двое: user_id = 3 (staff) и user_id = 4 (admin).

-- -----------------------------------------------------------------------------
-- 4A. Уровень REPEATABLE READ — Write Skew ВОСПРОИЗВОДИТСЯ (остаётся 0 активных!)
-- -----------------------------------------------------------------------------

-- [T1] Шаг 1: проверяем, сколько активных staff/admin (видит 2 -> можно деактивировать 3)
BEGIN;
SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;
SELECT COUNT(*) AS active_staff_cnt
  FROM app_user
 WHERE role IN ('staff', 'admin') AND is_active;
-- Ожидается: 2

-- [T2] Шаг 2: проверяем, сколько активных staff/admin (видит 2 -> можно деактивировать 4)
BEGIN;
SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;
SELECT COUNT(*) AS active_staff_cnt
  FROM app_user
 WHERE role IN ('staff', 'admin') AND is_active;
-- Ожидается: 2

-- [T1] Шаг 3: деактивируем user_id = 3 (elena.kuznetsova)
UPDATE app_user SET is_active = false WHERE user_id = 3;

-- [T2] Шаг 4: деактивируем user_id = 4 (admin)
UPDATE app_user SET is_active = false WHERE user_id = 4;

-- [T1] Шаг 5: фиксируем T1
COMMIT;

-- [T2] Шаг 6: фиксируем T2 — на REPEATABLE READ коммит проходит успешно!
COMMIT;

-- [T1] Проверка инварианта:
SELECT user_id, email, role, is_active
  FROM app_user
 WHERE role IN ('staff', 'admin')
 ORDER BY user_id;
-- Ожидается: у обоих is_active = f (0 активных сотрудников -> инвариант нарушен!)

-- [T1] Сброс:
UPDATE app_user SET is_active = true WHERE user_id IN (3, 4);


-- -----------------------------------------------------------------------------
-- 4B. Уровень SERIALIZABLE (SSI) — Write Skew ПРЕДОТВРАЩЁН (SQLSTATE 40001)
-- -----------------------------------------------------------------------------

-- [T1] Шаг 1: проверяем количество активных staff/admin (SSI ставит SIRead-блокировку)
BEGIN;
SET TRANSACTION ISOLATION LEVEL SERIALIZABLE;
SELECT COUNT(*) AS active_staff_cnt
  FROM app_user
 WHERE role IN ('staff', 'admin') AND is_active;
-- Ожидается: 2

-- [T2] Шаг 2: проверяем количество активных staff/admin (SSI ставит SIRead-блокировку)
BEGIN;
SET TRANSACTION ISOLATION LEVEL SERIALIZABLE;
SELECT COUNT(*) AS active_staff_cnt
  FROM app_user
 WHERE role IN ('staff', 'admin') AND is_active;
-- Ожидается: 2

-- [T1] Шаг 3: деактивируем user_id = 3 (создаёт rw-зависимость T2 -> T1)
UPDATE app_user SET is_active = false WHERE user_id = 3;

-- [T2] Шаг 4: деактивируем user_id = 4 (создаёт обратную rw-зависимость T1 -> T2)
UPDATE app_user SET is_active = false WHERE user_id = 4;

-- [T1] Шаг 5: фиксируем T1 — успешно
COMMIT;

-- [T2] Шаг 6: пытаемся зафиксировать T2 — SSI обнаруживает опасную структуру rw-зависимостей
COMMIT;
-- Ожидается ОШИБКА:
--   ERROR:  could not serialize access due to read/write dependencies among transactions
--   DETAIL: Reason code: Canceled on identification as a pivot, during commit attempt.
--   SQLSTATE: 40001 (serialization_failure)

-- [T1] Проверка инварианта (остался 1 активный сотрудник — user_id = 4) и сброс:
SELECT user_id, email, role, is_active
  FROM app_user
 WHERE role IN ('staff', 'admin')
 ORDER BY user_id;
UPDATE app_user SET is_active = true WHERE user_id IN (3, 4);
