-- =============================================================================
-- Практика 5, Часть 2. Воспроизведение и устранение Deadlock (взаимоблокировки)
-- Проект: «Coworking Hub» (PostgreSQL 16)
-- =============================================================================
--
-- Как запускать:
--   Откройте два терминала с psql:
--     Терминал 1 (Сессия T1): docker compose exec db psql -U app -d coworking
--     Терминал 2 (Сессия T2): docker compose exec db psql -U app -d coworking
--
--   После воспроизведения Части А проверьте серверный лог PostgreSQL:
--     docker compose logs db --tail=40
--
-- Исходные значения:
--   space_id = 4 (MR-201, hourly_rate = 1800.00)
--   space_id = 5 (DS-205, hourly_rate = 400.00)
-- =============================================================================


-- =============================================================================
-- ЧАСТЬ А. ВОСПРОИЗВЕДЕНИЕ DEADLOCK (разный порядок блокировки строк 4 и 5)
-- =============================================================================
-- T1 захватывает строку space_id = 4, затем запрашивает space_id = 5.
-- T2 захватывает строку space_id = 5, затем запрашивает space_id = 4.
-- Возникает цикл ожидания T1 -> T2 -> T1. По истечении deadlock_timeout (1s)
-- детектор взаимоблокировок PostgreSQL откатывает одну из транзакций с кодом
-- SQLSTATE 40P01 (deadlock_detected), позволяя второй успешно завершиться.

-- [T1] Шаг 1: блокируем строку space_id = 4 (MR-201)
BEGIN;
UPDATE space SET hourly_rate = hourly_rate + 100.00 WHERE space_id = 4;
-- Результат: UPDATE 1 (T1 удерживает исключительную блокировку строки space_id = 4)

-- [T2] Шаг 2: блокируем строку space_id = 5 (DS-205)
BEGIN;
UPDATE space SET hourly_rate = hourly_rate + 100.00 WHERE space_id = 5;
-- Результат: UPDATE 1 (T2 удерживает исключительную блокировку строки space_id = 5)

-- [T1] Шаг 3: пытаемся обновить space_id = 5 -> T1 ПЕРЕХОДИТ В ОЖИДАНИЕ (ждёт T2)
UPDATE space SET hourly_rate = hourly_rate + 100.00 WHERE space_id = 5;
-- (команда зависает в ожидании снятия блокировки T2)

-- [T2] Шаг 4: пытаемся обновить space_id = 4 -> ЗАМЫКАЕТСЯ ЦИКЛ ОЖИДАНИЯ (DEADLOCK!)
UPDATE space SET hourly_rate = hourly_rate + 100.00 WHERE space_id = 4;
-- Через deadlock_timeout = 1s PostgreSQL прерывает одну из транзакций:
--   ERROR:  deadlock detected
--   DETAIL: Process <PID_2> waits for ShareLock on transaction <XID_1>; blocked by process <PID_1>.
--           Process <PID_1> waits for ShareLock on transaction <XID_2>; blocked by process <PID_2>.
--   HINT:   See server log for query details.
--   SQLSTATE: 40P01

-- [Жертва deadlock (обычно T2)] Шаг 5: закрываем прерванную транзакцию
ROLLBACK;

-- [Выжившая транзакция (обычно T1)] Шаг 6: UPDATE 1 завершается, фиксируем
COMMIT;

-- [T1] Проверка и сброс исходных тарифов перед Частью Б:
SELECT space_id, code, hourly_rate FROM space WHERE space_id IN (4, 5) ORDER BY space_id;
UPDATE space SET hourly_rate = 1800.00 WHERE space_id = 4;
UPDATE space SET hourly_rate =  400.00 WHERE space_id = 5;


-- =============================================================================
-- ЧАСТЬ Б. ИСПРАВЛЕНИЕ DEADLOCK (единый канонический порядок блокировок)
-- =============================================================================
-- Правило предотвращения deadlock: все транзакции, изменяющие несколько строк
-- одного ресурса, обязаны захватывать блокировки в строго одинаковом
-- детерминированном порядке (например, ORDER BY space_id ASC).
-- Граф ожидания остаётся ациклическим: T2 спокойно ждёт завершения T1.

-- [T1] Шаг 1: захватываем блокировки на space_id IN (4, 5) в порядке возрастания PK
BEGIN;
SELECT space_id, code, hourly_rate
  FROM space
 WHERE space_id IN (4, 5)
 ORDER BY space_id
   FOR UPDATE;
-- Результат: 2 строки (T1 атомарно удерживает блокировки на 4, затем на 5)

-- [T2] Шаг 2: пытаемся захватить блокировки в ТОМ ЖЕ каноническом порядке
BEGIN;
SELECT space_id, code, hourly_rate
  FROM space
 WHERE space_id IN (4, 5)
 ORDER BY space_id
   FOR UPDATE;
-- T2 переходит в ожидание на первой же строке (space_id = 4), не удерживая
-- при этом space_id = 5 -> цикл ожидания невозможен!

-- [T1] Шаг 3: обновляем обе строки и фиксируем транзакцию
UPDATE space SET hourly_rate = hourly_rate + 100.00 WHERE space_id = 4;
UPDATE space SET hourly_rate = hourly_rate + 100.00 WHERE space_id = 5;
COMMIT;

-- [T2] Шаг 4: сразу после COMMIT T1 блокировка освобождается, SELECT FOR UPDATE
-- возвращает уже актуальные версии строк (1900.00 и 500.00);
-- теперь T2 обновляет строки даже в обратном порядке (5, затем 4) без deadlock!
UPDATE space SET hourly_rate = hourly_rate + 100.00 WHERE space_id = 5;
UPDATE space SET hourly_rate = hourly_rate + 100.00 WHERE space_id = 4;
COMMIT;

-- [T1] Проверка итоговых значений (обе транзакции прошли: 2000.00 и 600.00) и сброс:
SELECT space_id, code, hourly_rate FROM space WHERE space_id IN (4, 5) ORDER BY space_id;
UPDATE space SET hourly_rate = 1800.00 WHERE space_id = 4;
UPDATE space SET hourly_rate =  400.00 WHERE space_id = 5;
