# Транзакции и конкурентный доступ — «Coworking Hub»

Отчёт по **Практике 5** выполнен на реальной базе данных проекта **«Coworking Hub»** (`PostgreSQL 16.14`, контейнер `course_db`, БД `coworking`, пользователь `app`, схема [schema.sql](../schema.sql), базовый набор данных из [queries/02_constraints.sql](../queries/02_constraints.sql)).

Воспроизводимые SQL-скрипты:
- [queries/05_concurrency_anomalies.sql](../queries/05_concurrency_anomalies.sql) — пошаговые сценарии аномалий для двух терминалов `psql`;
- [queries/05_deadlock.sql](../queries/05_deadlock.sql) — воспроизведение и устранение взаимоблокировки (deadlock);
- [queries/05_double_booking.sql](../queries/05_double_booking.sql) — функции защиты от двойного бронирования (`book_space_pessimistic`, `book_space_exclude`).

### Базовые параметры стенда и исходные данные

Проверено запросами `SHOW default_transaction_isolation; SHOW deadlock_timeout;` в `course_db`:
- `default_transaction_isolation = read committed`;
- `deadlock_timeout = 1s`;
- ключевые строки для экспериментов:
  - `space`: `space_id = 4` (`MR-201`, `hourly_rate = 1800.00`, `status = 'active'`), `space_id = 5` (`DS-205`, `hourly_rate = 400.00`, `status = 'active'`);
  - `app_user`: `user_id = 1` (`ivan.petrov@coworking.ru`, `member`), `user_id = 2` (`anna.smirnova@coworking.ru`, `member`), `user_id = 3` (`elena.kuznetsova@coworking.ru`, `staff`, `is_active = true`), `user_id = 4` (`admin@coworking.ru`, `admin`, `is_active = true`);
  - `booking`: 4 базовые брони для `space_id = 4` (`BK-2026-0001` .. `BK-2026-0004`) и 1 бронь для `space_id = 5` (`BK-2026-0005`).

---

## Часть 1. Воспроизведение аномалий конкурентного доступа в двух сессиях

### 1.1 Особенности реализации уровней изоляции в PostgreSQL 16

PostgreSQL использует многоверсионное управление конкурентным доступом (**MVCC** — Multi-Version Concurrency Control), благодаря чему читатели не блокируют писателей, а писатели не блокируют читателей. Реализация стандартных уровней изоляции в PostgreSQL 16 имеет три принципиальные особенности по сравнению с минимальными требованиями стандарта SQL-92:

1. **`READ UNCOMMITTED` → эквивалентен `READ COMMITTED`.** Синтаксис `SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED` принимается для совместимости со стандартом, но движок MVCC никогда не показывает незафиксированные версии кортежей (`xmin` незавершённой транзакции невидим другим сессиям). Аномалия **Dirty Read (грязное чтение)** в PostgreSQL невозможна ни на одном уровне изоляции.
2. **`REPEATABLE READ` реализован как Snapshot Isolation (изоляция снимков).** Снимок видимости фиксируется при выполнении первого оператора транзакции (а не каждого отдельного запроса, как в `READ COMMITTED`). Это автоматически устраняет не только **Non-repeatable read**, но и **Phantom read** и **Lost update** (при конкурентном обновлении одной и той же строки вторая транзакция получает `SQLSTATE 40001`).
3. **`SERIALIZABLE` реализован через SSI (Serializable Snapshot Isolation).** Поверх снимков MVCC отслеживаются предикатные блокировки чтения (`SIReadLock`) и граф зависимостей чтение-запись (`rw-dependencies`). Это устраняет единственную существенную аномалию, остающуюся на уровне `REPEATABLE READ`, — **Write Skew (перекос записи)**.

#### Контрольная проверка невозможности Dirty Read (`READ UNCOMMITTED`)

| Шаг | Сессия T1 | Сессия T2 |
| --- | --- | --- |
| 1 | `BEGIN; SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;`<br>`UPDATE space SET hourly_rate = 9999.00 WHERE space_id = 4;` → `UPDATE 1` | — |
| 2 | — | `BEGIN; SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;`<br>`SELECT space_id, code, hourly_rate FROM space WHERE space_id = 4;` → **`1800.00`**<br>`COMMIT;` |
| 3 | `ROLLBACK;` | — |

Незафиксированное значение `9999.00` не попадает в выборку T2 даже при явно заданном `READ UNCOMMITTED`.

---

### 1.2 Non-repeatable read (неповторяемое чтение)

**Сценарий:** T1 дважды читает тариф `hourly_rate` переговорной `MR-201` (`space_id = 4`). Между двумя чтениями T2 изменяет тариф с `1800.00` на `2200.00` и фиксирует транзакцию.

#### Воспроизведение на `READ COMMITTED` (аномалия присутствует)

| Шаг | Сессия T1 (`READ COMMITTED`) | Сессия T2 (`READ COMMITTED`) |
| --- | --- | --- |
| 1 | `BEGIN;`<br>`SET TRANSACTION ISOLATION LEVEL READ COMMITTED;`<br>`SELECT space_id, code, hourly_rate FROM space WHERE space_id = 4;` | — |
| 2 | — | `BEGIN;`<br>`SET TRANSACTION ISOLATION LEVEL READ COMMITTED;`<br>`UPDATE space SET hourly_rate = 2200.00 WHERE space_id = 4;`<br>`COMMIT;` |
| 3 | `SELECT space_id, code, hourly_rate FROM space WHERE space_id = 4;`<br>`COMMIT;` | — |

Фактический вывод `psql`:

```text
-- Сессия T1 (Шаг 1)
BEGIN
SET
 space_id |  code  | hourly_rate 
----------+--------+-------------
        4 | MR-201 |     1800.00
(1 row)

-- Сессия T2 (Шаг 2)
BEGIN
SET
UPDATE 1
COMMIT

-- Сессия T1 (Шаг 3)
 space_id |  code  | hourly_rate 
----------+--------+-------------
        4 | MR-201 |     2200.00
(1 row)

COMMIT
```

**Наблюдение:** в рамках одной транзакции T1 повторный `SELECT` по тому же ключу `space_id = 4` вернул `2200.00` вместо `1800.00`, поскольку на `READ COMMITTED` каждый оператор формирует новый снимок MVCC.

#### Исчезновение на `REPEATABLE READ` (аномалия устранена)

| Шаг | Сессия T1 (`REPEATABLE READ`) | Сессия T2 (`READ COMMITTED`) |
| --- | --- | --- |
| 1 | `BEGIN;`<br>`SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;`<br>`SELECT space_id, code, hourly_rate FROM space WHERE space_id = 4;` | — |
| 2 | — | `BEGIN;`<br>`SET TRANSACTION ISOLATION LEVEL READ COMMITTED;`<br>`UPDATE space SET hourly_rate = 2200.00 WHERE space_id = 4;`<br>`COMMIT;` |
| 3 | `SELECT space_id, code, hourly_rate FROM space WHERE space_id = 4;`<br>`COMMIT;` | — |

Фактический вывод `psql`:

```text
-- Сессия T1 (Шаг 1)
BEGIN
SET
 space_id |  code  | hourly_rate 
----------+--------+-------------
        4 | MR-201 |     1800.00
(1 row)

-- Сессия T2 (Шаг 2)
BEGIN
SET
UPDATE 1
COMMIT

-- Сессия T1 (Шаг 3)
 space_id |  code  | hourly_rate 
----------+--------+-------------
        4 | MR-201 |     1800.00
(1 row)

COMMIT

-- Сессия T1 (контрольный SELECT после COMMIT)
 space_id |  code  | hourly_rate 
----------+--------+-------------
        4 | MR-201 |     2200.00
(1 row)
```

**Вывод:** на уровне `REPEATABLE READ` T1 сохраняет снимок на всю транзакцию (`1800.00` → `1800.00`); новое значение `2200.00` становится видимым только после `COMMIT`.

---

### 1.3 Phantom read (фантомное чтение)

**Сценарий:** T1 дважды считает количество броней для `space_id = 4` (`COUNT(*)`). Между запросами T2 вставляет новую непересекающуюся бронь `BK-2026-5001` на `2026-12-11 [10:00, 12:00)` и делает `COMMIT`.

#### Воспроизведение на `READ COMMITTED` (аномалия присутствует)

| Шаг | Сессия T1 (`READ COMMITTED`) | Сессия T2 (`READ COMMITTED`) |
| --- | --- | --- |
| 1 | `BEGIN;`<br>`SET TRANSACTION ISOLATION LEVEL READ COMMITTED;`<br>`SELECT COUNT(*) AS bookings_cnt FROM booking WHERE space_id = 4;` | — |
| 2 | — | `BEGIN;`<br>`SET TRANSACTION ISOLATION LEVEL READ COMMITTED;`<br>`INSERT INTO booking (booking_code, space_id, user_id, booking_period, guests_count, status) VALUES ('BK-2026-5001', 4, 1, tstzrange('2026-12-11 10:00+03', '2026-12-11 12:00+03', '[)'), 2, 'confirmed');`<br>`COMMIT;` |
| 3 | `SELECT COUNT(*) AS bookings_cnt FROM booking WHERE space_id = 4;`<br>`COMMIT;` | — |

Фактический вывод `psql`:

```text
-- Сессия T1 (Шаг 1)
BEGIN
SET
 bookings_cnt 
--------------
            4
(1 row)

-- Сессия T2 (Шаг 2)
BEGIN
SET
INSERT 0 1
COMMIT

-- Сессия T1 (Шаг 3)
 bookings_cnt 
--------------
            5
(1 row)

COMMIT
```

#### Исчезновение на `REPEATABLE READ` (особенность PostgreSQL)

| Шаг | Сессия T1 (`REPEATABLE READ`) | Сессия T2 (`READ COMMITTED`) |
| --- | --- | --- |
| 1 | `BEGIN;`<br>`SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;`<br>`SELECT COUNT(*) AS bookings_cnt FROM booking WHERE space_id = 4;` | — |
| 2 | — | `BEGIN;`<br>`SET TRANSACTION ISOLATION LEVEL READ COMMITTED;`<br>`INSERT INTO booking (...) VALUES ('BK-2026-5001', 4, 1, ...);`<br>`COMMIT;` |
| 3 | `SELECT COUNT(*) AS bookings_cnt FROM booking WHERE space_id = 4;`<br>`COMMIT;` | — |

Фактический вывод `psql`:

```text
-- Сессия T1 (Шаг 1)
BEGIN
SET
 bookings_cnt 
--------------
            4
(1 row)

-- Сессия T2 (Шаг 2)
BEGIN
SET
INSERT 0 1
COMMIT

-- Сессия T1 (Шаг 3)
 bookings_cnt 
--------------
            4
(1 row)

COMMIT

-- Сессия T1 (контрольный SELECT после COMMIT)
 bookings_cnt 
--------------
            5
(1 row)
```

**Вывод:** в отличие от минимальных требований стандарта SQL-92 (который допускает фантомы на `REPEATABLE READ` и требует их устранения лишь на `SERIALIZABLE`), в PostgreSQL фантомное чтение полностью исчезает **уже на уровне `REPEATABLE READ`** благодаря MVCC Snapshot Isolation.

---

### 1.4 Lost update (потерянное обновление)

**Сценарий (read-modify-write в приложении):** два администратора одновременно открывают карточку переговорной `MR-201` (`hourly_rate = 1800.00`). Первый увеличивает тариф на `+200` (приложение вычисляет `2000.00`), второй — на `+300` (приложение вычисляет `2100.00`). Ожидаемая сумма обоих независимых изменений — `2300.00`.

#### Воспроизведение на `READ COMMITTED` (аномалия присутствует)

| Шаг | Сессия T1 (`READ COMMITTED`) | Сессия T2 (`READ COMMITTED`) |
| --- | --- | --- |
| 1 | `BEGIN; SET TRANSACTION ISOLATION LEVEL READ COMMITTED;`<br>`SELECT space_id, code, hourly_rate FROM space WHERE space_id = 4;` → `1800.00` | — |
| 2 | — | `BEGIN; SET TRANSACTION ISOLATION LEVEL READ COMMITTED;`<br>`SELECT space_id, code, hourly_rate FROM space WHERE space_id = 4;` → `1800.00` |
| 3 | `UPDATE space SET hourly_rate = 2000.00 WHERE space_id = 4;`<br>`COMMIT;` | — |
| 4 | — | `UPDATE space SET hourly_rate = 2100.00 WHERE space_id = 4;`<br>`COMMIT;` |

Фактический вывод `psql`:

```text
-- Сессия T1 (Шаг 1 и Шаг 3)
BEGIN
SET
 space_id |  code  | hourly_rate 
----------+--------+-------------
        4 | MR-201 |     1800.00
(1 row)
UPDATE 1
COMMIT

-- Сессия T2 (Шаг 2 и Шаг 4)
BEGIN
SET
 space_id |  code  | hourly_rate 
----------+--------+-------------
        4 | MR-201 |     1800.00
(1 row)
UPDATE 1
COMMIT

-- Итоговое состояние в БД:
 space_id |  code  | hourly_rate 
----------+--------+-------------
        4 | MR-201 |     2100.00
(1 row)
```

**Наблюдение:** повышение от T1 (`+200.00`) полностью перезаписано и потеряно (`2100.00` вместо `2300.00`).

> **Нюанс PostgreSQL (атомарный `UPDATE` vs read-modify-write):** если обе транзакции на уровне `READ COMMITTED` выполняют не абсолютную перезапись из кода приложения, а относительный SQL-оператор (`UPDATE space SET hourly_rate = hourly_rate + 200.00` в T1 и `hourly_rate + 300.00` в T2), потерянного обновления не происходит. Вторая транзакция ждёт освобождения строковой блокировки, перечитывает последнюю зафиксированную версию кортежа через механизм `EvalPlanQual` (EPQ) и корректно вычисляет `2000.00 + 300.00 = 2300.00` (проверено вживую на `course_db`: итоговое значение `2300.00`).

#### Предотвращение на `REPEATABLE READ` и `SERIALIZABLE` (`SQLSTATE 40001`)

| Шаг | Сессия T1 (`REPEATABLE READ` / `SERIALIZABLE`) | Сессия T2 (`REPEATABLE READ` / `SERIALIZABLE`) |
| --- | --- | --- |
| 1 | `BEGIN; SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;`<br>`SELECT space_id, code, hourly_rate FROM space WHERE space_id = 4;` → `1800.00` | — |
| 2 | — | `BEGIN; SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;`<br>`SELECT space_id, code, hourly_rate FROM space WHERE space_id = 4;` → `1800.00` |
| 3 | `UPDATE space SET hourly_rate = 2000.00 WHERE space_id = 4;`<br>`COMMIT;` | — |
| 4 | — | `UPDATE space SET hourly_rate = 2100.00 WHERE space_id = 4;` → **`ERROR 40001`**<br>`ROLLBACK;` |

Фактический вывод `psql` (идентичен для `REPEATABLE READ` и `SERIALIZABLE`):

```text
-- Сессия T1 (Шаг 3)
UPDATE 1
COMMIT

-- Сессия T2 (Шаг 4)
ERROR:  40001: could not serialize access due to concurrent update
LOCATION:  ExecUpdate, nodeModifyTable.c:2418
ROLLBACK

-- Итоговое состояние в БД (изменение T1 сохранено):
 space_id |  code  | hourly_rate 
----------+--------+-------------
        4 | MR-201 |     2000.00
(1 row)
```

**Вывод:** начиная с уровня `REPEATABLE READ`, PostgreSQL реализует правило *First-Committer-Wins*: попытка обновить кортеж, изменённый другой транзакцией после создания снимка, немедленно завершается ошибкой `SQLSTATE 40001` (`serialization_failure`). Приложение перехватывает `40001` и повторяет транзакцию уже поверх актуального значения `2000.00`.

---

### 1.5 Бонус: Write Skew (перекос записи) — зачем в PostgreSQL нужен `SERIALIZABLE`

Поскольку в PostgreSQL уровень `REPEATABLE READ` уже устраняет `Non-repeatable read`, `Phantom read` и `Lost update`, возникает закономерный вопрос: какую аномалию предотвращает только `SERIALIZABLE`? Ответ — **Write Skew (перекос записи)**: две транзакции читают пересекающееся множество строк для проверки общего инварианта, а затем изменяют **разные** строки.

**Бизнес-инвариант «Coworking Hub»:** в системе должен оставаться как минимум один активный сотрудник с административными правами (`role IN ('staff', 'admin') AND is_active = true`). Исходно активны двое: `user_id = 3` (`staff`) и `user_id = 4` (`admin`).

#### Воспроизведение на `REPEATABLE READ` (инвариант нарушен: 0 активных сотрудников)

| Шаг | Сессия T1 (`REPEATABLE READ`) | Сессия T2 (`REPEATABLE READ`) |
| --- | --- | --- |
| 1 | `BEGIN; SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;`<br>`SELECT COUNT(*) AS active_staff_cnt FROM app_user WHERE role IN ('staff', 'admin') AND is_active;` → `2` | — |
| 2 | — | `BEGIN; SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;`<br>`SELECT COUNT(*) AS active_staff_cnt FROM app_user WHERE role IN ('staff', 'admin') AND is_active;` → `2` |
| 3 | `UPDATE app_user SET is_active = false WHERE user_id = 3;` | — |
| 4 | — | `UPDATE app_user SET is_active = false WHERE user_id = 4;` |
| 5 | `COMMIT;` → `COMMIT` | — |
| 6 | — | `COMMIT;` → **`COMMIT`** |

Фактический итог в БД после шага 6:

```text
 user_id |             email             | role  | is_active 
---------+-------------------------------+-------+-----------
       3 | elena.kuznetsova@coworking.ru | staff | f
       4 | admin@coworking.ru            | admin | f
(2 rows)
```

Обе транзакции зафиксировались без конфликта записи (изменялись разные строки `user_id = 3` и `user_id = 4`), но инвариант системы нарушен — активных `staff`/`admin` осталось `0`.

#### Предотвращение на `SERIALIZABLE` (SSI — `SQLSTATE 40001`)

При выполнении тех же 6 шагов с `SET TRANSACTION ISOLATION LEVEL SERIALIZABLE` механизм SSI фиксирует взаимные `rw-dependencies` (`T1` прочитал строку `4`, которую обновил `T2`; `T2` прочитал строку `3`, которую обновил `T1`). При попытке фиксации T2 на шаге 6 PostgreSQL прерывает транзакцию:

```text
-- Сессия T1 (Шаг 5)
COMMIT

-- Сессия T2 (Шаг 6)
ERROR:  40001: could not serialize access due to read/write dependencies among transactions
DETAIL:  Reason code: Canceled on identification as a pivot, during commit attempt.
HINT:  The transaction might succeed if retried.
LOCATION:  PreCommit_CheckForSerializationFailure, predicate.c:4662

-- Итоговое состояние в БД (инвариант сохранён — user_id = 4 остался активен):
 user_id |             email             | role  | is_active 
---------+-------------------------------+-------+-----------
       3 | elena.kuznetsova@coworking.ru | staff | f
       4 | admin@coworking.ru            | admin | t
(2 rows)
```

---

### 1.6 Сводная матрица аномалий (Стандарт SQL-92 vs PostgreSQL 16)

| Уровень изоляции | Dirty Read | Non-repeatable Read | Phantom Read | Lost Update (read-modify-write) | Write Skew |
| --- | --- | --- | --- | --- | --- |
| **`READ UNCOMMITTED`** | SQL-92: возможна<br>**PG 16: невозможна** | Возможна | Возможна | Возможна | Возможна |
| **`READ COMMITTED`** *(по умолчанию в PG)* | Невозможна | **Воспроизведена** (`1800 → 2200`) | **Воспроизведена** (`4 → 5`) | **Воспроизведена** (`2100` вместо `2300`)* | Возможна |
| **`REPEATABLE READ`** | Невозможна | **Исчезает** (`1800 → 1800`) | SQL-92: возможна<br>**PG 16: исчезает** (`4 → 4`) | **Исчезает** (`SQLSTATE 40001`) | **Воспроизведена** (`0` активных staff/admin) |
| **`SERIALIZABLE`** *(SSI)* | Невозможна | Невозможна | Невозможна | Невозможна (`SQLSTATE 40001`) | **Исчезает** (`SQLSTATE 40001`, SSI) |

*\*При атомарном SQL `UPDATE space SET hourly_rate = hourly_rate + delta` в PostgreSQL на `READ COMMITTED` Lost Update не возникает благодаря `EvalPlanQual`.*

**Итог — на каком минимальном уровне в PostgreSQL 16 исчезает каждая аномалия:**
- **Dirty read:** невозможна на всех уровнях (включая `READ UNCOMMITTED`).
- **Non-repeatable read:** исчезает на `REPEATABLE READ`.
- **Phantom read:** исчезает уже на `REPEATABLE READ` (строже стандарта SQL-92).
- **Lost update:** исчезает на `REPEATABLE READ` (`SQLSTATE 40001`).
- **Write skew:** исчезает только на `SERIALIZABLE` (`SQLSTATE 40001`, SSI).

---

## Часть 2. Воспроизведение и устранение Deadlock (взаимоблокировки)

### 2.1 Воспроизведение взаимоблокировки в двух сессиях

Сценарий ([queries/05_deadlock.sql](../queries/05_deadlock.sql), Часть А): две транзакции обновляют тарифы двух пространств (`space_id = 4` и `space_id = 5`) в **противоположном порядке**.

| Шаг | Сессия T1 (PID `1886`, XID `2459`) | Сессия T2 (PID `1893`, XID `2460`) |
| --- | --- | --- |
| 1 | `BEGIN;`<br>`UPDATE space SET hourly_rate = hourly_rate + 100.00 WHERE space_id = 4;` → `UPDATE 1` | — |
| 2 | — | `BEGIN;`<br>`UPDATE space SET hourly_rate = hourly_rate + 100.00 WHERE space_id = 5;` → `UPDATE 1` |
| 3 | `UPDATE space SET hourly_rate = hourly_rate + 100.00 WHERE space_id = 5;`<br>*(блокируется в ожидании T2)* | — |
| 4 | — | `UPDATE space SET hourly_rate = hourly_rate + 100.00 WHERE space_id = 4;`<br>*(замыкает цикл ожидания T1 ↔ T2)* |
| 5 | Через `1.005 s` (`deadlock_timeout = 1s`): **`ERROR: 40P01: deadlock detected`**<br>`ROLLBACK;` | Немедленно разблокируется (`1.002 s`): **`UPDATE 1`**<br>`COMMIT;` |

Итоговые значения в БД после фиксации выжившей транзакции T2:
- `space_id = 4` (`MR-201`): `1900.00` (применено только обновление T2);
- `space_id = 5` (`DS-205`): `500.00` (применено только обновление T2);
- изменения T1 полностью откачены.

### 2.2 Реальный лог сервера PostgreSQL (`docker compose logs db`) и разбор

```text
course_db  | 2026-12-24 14:49:33.185 UTC [1886] ERROR:  deadlock detected
course_db  | 2026-12-24 14:49:33.185 UTC [1886] DETAIL:  Process 1886 waits for ShareLock on transaction 2460; blocked by process 1893.
course_db  | 	Process 1893 waits for ShareLock on transaction 2459; blocked by process 1886.
course_db  | 	Process 1886: UPDATE space SET hourly_rate = hourly_rate + 100.00 WHERE space_id = 5;
course_db  | 	Process 1893: UPDATE space SET hourly_rate = hourly_rate + 100.00 WHERE space_id = 4;
course_db  | 2026-12-24 14:49:33.185 UTC [1886] HINT:  See server log for query details.
course_db  | 2026-12-24 14:49:33.185 UTC [1886] CONTEXT:  while updating tuple (0,43) in relation "space"
course_db  | 2026-12-24 14:49:33.185 UTC [1886] STATEMENT:  UPDATE space SET hourly_rate = hourly_rate + 100.00 WHERE space_id = 5;
```

**Построчный разбор серверного лога:**
1. `[1886] ERROR: deadlock detected` — детектор взаимоблокировок сработал в backend-процессе с PID `1886` (T1), так как T1 встала в ожидание чуть раньше T2 и первой исчерпала таймер `deadlock_timeout = 1s` (`1.005 s`). Именно этот процесс выбран жертвой отката (`SQLSTATE 40P01`).
2. `Process 1886 waits for ShareLock on transaction 2460; blocked by process 1893` — при попытке обновить кортеж, изменённый незафиксированной транзакцией `2460` (T2), процесс `1886` запрашивает `ShareLock` на идентификатор транзакции (`transactionid`) `2460` (в PostgreSQL строковые блокировки хранятся в заголовке кортежа `xmax`, а ожидание завершения блокирующей транзакции реализуется через ожидание `ShareLock` на её `xid`).
3. `Process 1893 waits for ShareLock on transaction 2459; blocked by process 1886` — обратная дуга графа ожидания: T2 (`1893`) ждёт завершения транзакции `2459` (T1). Граф ожидания содержит цикл `1886 → 1893 → 1886`.
4. Строки `Process 1886: UPDATE ... WHERE space_id = 5;` и `Process 1893: UPDATE ... WHERE space_id = 4;` — точные SQL-запросы участников цикла (видны в серверном логе, клиенту отправляется лишь `HINT: See server log for query details`).
5. `CONTEXT: while updating tuple (0,43) in relation "space"` — физический адрес (`ctid`: страница `0`, смещение `43`) кортежа таблицы `space` (`space_id = 5`), на котором заблокировалась жертва.

### 2.3 Исправление deadlock: канонический порядок блокировок + retry

**Архитектурное исправление** ([queries/05_deadlock.sql](../queries/05_deadlock.sql), Часть Б): обе транзакции перед обновлением захватывают строковые блокировки целевых записей в едином детерминированном порядке возрастания первичного ключа (`ORDER BY space_id ASC`):

```sql
BEGIN;
SELECT space_id, code, hourly_rate
  FROM space
 WHERE space_id IN (4, 5)
 ORDER BY space_id
   FOR UPDATE;
-- Далее UPDATE допустимы в любом порядке — все строки уже заблокированы
```

**Результат контрольного прогона на `course_db`:**
1. T1 захватила блокировки на `space_id IN (4, 5)` (`hourly_rate`: `1800.00` и `400.00`).
2. T2 выполнила тот же `SELECT ... ORDER BY space_id FOR UPDATE` и перешла в ожидание на первой же строке `space_id = 4`, не удерживая `space_id = 5`.
3. T1 намеренно удерживала блокировку `1.2 s` (дольше `deadlock_timeout = 1s`), обновила обе строки (`+100.00`) и выполнила `COMMIT`.
4. T2 ожидала `1.266 s` **без deadlock**, после `COMMIT` T1 немедленно получила актуальные значения (`1900.00` и `500.00`), выполнила обновления в обратном порядке (`space_id = 5`, затем `space_id = 4`) и успешно зафиксировалась.
5. Итог в БД: `MR-201 = 2000.00`, `DS-205 = 600.00` — обе транзакции завершились успешно.

**Дополнительная мера на уровне приложения:** даже при соблюдении канонического порядка блокировок приложение обязано обрабатывать `SQLSTATE 40P01` (`deadlock_detected`) и `SQLSTATE 40001` (`serialization_failure`) коротким ограниченным циклом повтора транзакции с экспоненциальной задержкой и случайным джиттером (jitter).

---

## Часть 3. Защита от двойного бронирования: два подхода и сравнение

Задача: гарантировать, что для одного пространства (`space_id`) в таблице `booking` не могут одновременно существовать две активные брони (`status IN ('pending', 'confirmed', 'checked_in')`) с пересекающимися интервалами `booking_period`.

### 3.1 Подход 1: пессимистическая блокировка родительской строки `space` (`FOR UPDATE`)

Реализация — функция `book_space_pessimistic(p_space_id, p_user_id, p_booking_code, p_period, p_guests)` в [queries/05_double_booking.sql](../queries/05_double_booking.sql):
1. Выполняется `SELECT s.status, s.is_bookable FROM space AS s WHERE s.space_id = p_space_id FOR UPDATE;` — захватывается исключительная строковая блокировка на родительской строке бронируемого помещения; проверяется существование и доступность помещения (`is_bookable = true`, `status = 'active'`).
2. Под защитой блокировки проверяется `IF EXISTS (SELECT 1 FROM booking WHERE space_id = p_space_id AND status IN ('pending', 'confirmed', 'checked_in') AND booking_period && p_period)`.
3. При наличии пересечения возвращается `(false, NULL, 'CONFLICT: слот уже занят (pessimistic lock)')`; иначе выполняется `INSERT INTO booking ...` и возвращается `(true, booking_id, 'OK: ...')`.

#### Почему `SELECT ... FROM booking ... FOR UPDATE` на свободном слоте НЕ работает

Наивная попытка заменить блокировку `space` запросом:

```sql
SELECT booking_id FROM booking
 WHERE space_id = $1 AND booking_period && $2
   FOR UPDATE;
```

**не защищает от двойного бронирования** на свободном слоте. Оператор `FOR UPDATE` в PostgreSQL блокирует исключительно **существующие строки**, возвращённые выборкой. Когда слот свободен, обе параллельные транзакции T1 и T2 получают `0` строк, не устанавливают ни одной строковой блокировки, обе считают интервал свободным и одновременно выполняют `INSERT` — классическая гонка **TOCTOU** (*Time-of-Check to Time-of-Use*). Блокировка всегда существующей родительской строки в `space` устраняет эту гонку (при работе в режиме `READ COMMITTED`, где `IF EXISTS` после снятия блокировки получает свежий снимок и видит зафиксированную бронь T1).

---

### 3.2 Подход 2: декларативное ограничение `EXCLUDE USING gist` + обработка `SQLSTATE 23P01`

В [schema.sql](../schema.sql) уже определено ограничение целостности на уровне СУБД (с расширением `btree_gist`):

```sql
CONSTRAINT excl_booking_no_overlap EXCLUDE USING gist (
    space_id WITH =,
    booking_period WITH &&
) WHERE (status IN ('pending', 'confirmed', 'checked_in'))
```

Функция `book_space_exclude(...)` в [queries/05_double_booking.sql](../queries/05_double_booking.sql) **не блокирует** строку в `space`, сразу выполняет `INSERT INTO booking ...` и перехватывает исключение:
- `WHEN exclusion_violation` (`SQLSTATE 23P01`) → возвращает `(false, NULL, 'CONFLICT: слот уже занят (SQLSTATE 23P01)')`;
- `WHEN deadlock_detected` (`SQLSTATE 40P01`) → возвращает `(false, NULL, 'CONFLICT: конкурентная вставка в тот же слот (SQLSTATE 40P01)')`.

> **Технический нюанс PostgreSQL при микросекундной коллизии в GiST `EXCLUDE`:** при вставке в `booking` PostgreSQL сначала добавляет кортеж в таблицу и GiST-индекс `excl_booking_no_overlap`, а затем запускает проверку `check_exclusion_or_unique_constraint()`. Если две транзакции дошли до этой точки одновременно на **одном и том же свободном слоте**, каждая из них видит незафиксированный кортеж конкурента и ждёт `ShareLock` на его XID, что вызывает `SQLSTATE 40P01` (`deadlock detected while checking exclusion constraint`). Одна транзакция откатывается (двойной брони по-прежнему не возникает!), а вторая успешно фиксируется. В живом эксперименте без обработки `40P01` это явление было зафиксировано напрямую, поэтому корректный клиентский код обязан обрабатывать `23P01` как `409 Conflict`, а при `40P01` выполнять повторную попытку (которая мгновенно получит `23P01` → `409 Conflict`, если победитель уже зафиксировался).

#### Пример обработки на уровне приложения (Python `psycopg` v3 → HTTP `409 Conflict`)

```python
import random
import time
import psycopg
from psycopg.errors import DeadlockDetected, ExclusionViolation

def create_booking(conn: psycopg.Connection, space_id: int, user_id: int,
                   booking_code: str, starts_at: str, ends_at: str, guests: int = 1) -> tuple[int, dict]:
    sql = """
        INSERT INTO booking (booking_code, space_id, user_id, booking_period, guests_count, status)
        VALUES (%s, %s, %s, tstzrange(%s, %s, '[)'), %s, 'confirmed')
        RETURNING booking_id;
    """
    for attempt in range(3):
        try:
            with conn.transaction():
                row = conn.execute(sql, (booking_code, space_id, user_id, starts_at, ends_at, guests)).fetchone()
                return 201, {"booking_id": row[0], "status": "confirmed"}
        except ExclusionViolation:  # SQLSTATE 23P01
            return 409, {"error": "slot_already_booked", "sqlstate": "23P01"}
        except DeadlockDetected:    # SQLSTATE 40P01 (микросекундная коллизия в GiST)
            if attempt == 2:
                return 409, {"error": "concurrent_booking_conflict", "sqlstate": "40P01"}
            time.sleep(random.uniform(0.01, 0.05))
```

*Примечание:* перехват `ExclusionViolation` напрямую в коде приложения предпочтительнее обёртки с `BEGIN ... EXCEPTION` в PL/pgSQL на высоконагруженных системах, поскольку блок `EXCEPTION` в PL/pgSQL создаёт неявную подтранзакцию (`SAVEPOINT` / `subxid`).

---

### 3.3 Результаты живых параллельных экспериментов на `course_db`

#### Тест 3.1. Конкурентная атака на один и тот же слот (`space_id = 4`, `[10:00, 12:00)`)

Параллельные сессии `psql` синхронизировались барьером (`threading.Barrier`) для одновременного запуска.

| Подход | Потоков | Успешных броней (`ok=t`) | Чистых отказов `CONFLICT` (`ok=f`) | Необработанных ошибок | Строк вставлено в `booking` | Время ответа (мин–макс) |
| --- | ---: | ---: | ---: | ---: | ---: | --- |
| Подход 1 (`book_space_pessimistic`) | 2 | **1** | **1** | 0 | **1** | 2.28 – 2.83 ms |
| Подход 2 (`book_space_exclude`) | 2 | **1** | **1** (`23P01`) | 0 | **1** | 1.93 – 2.27 ms |
| Подход 1 (`book_space_pessimistic`) | 10 | **1** | **9** | 0 | **1** | 2.39 – 8.01 ms |
| Подход 2 (`book_space_exclude`) | 10 | **1** | **9** (`23P01`) | 0 | **1** | 2.75 – 4.30 ms |

В обоих подходах инвариант соблюдён строго: при 2 и 10 одновременных конкурентах в БД вставляется ровно **1** бронь, остальные получают структурированный отказ `CONFLICT`.

#### Тест 3.2. Анализ активных блокировок (`pg_locks`)

Снимался живой срез `pg_locks` + `pg_blocking_pids(pid)` в момент, когда T1 выполнила бронирование `MR-201` (`space_id = 4`) на `[10:00, 11:00)` и ещё не сделала `COMMIT`, а T2 пытается забронировать **другой, непересекающийся слот** `[14:00, 15:00)` той же комнаты `MR-201`:

1. **Подход 1 (`book_space_pessimistic`) — непересекающиеся слоты одного `space_id = 4`:**

```text
 session |   locktype    |   relation    |        mode         | granted | tuple | blocked_by 
---------+---------------+---------------+---------------------+---------+-------+------------
 T1_lock | relation      | space         | RowShareLock        | t       | -     | {}
 T1_lock | relation      | booking       | RowExclusiveLock    | t       | -     | {}
 T1_lock | transactionid | -             | ExclusiveLock       | t       | -     | {}
 T2_lock | relation      | space         | RowShareLock        | t       | -     | {2076}
 T2_lock | tuple         | space         | AccessExclusiveLock | t       | 16    | {2076}
 T2_lock | transactionid | -             | ShareLock           | f       | -     | {2076}
```

**Результат:** T2 **заблокирована** (`granted = f`, `blocked_by = {2076}`) на кортеже `space` (`tuple = 16`, `space_id = 4`) и вынуждена ждать `COMMIT` T1, несмотря на то что интервалы `[10:00, 11:00)` и `[14:00, 15:00)` не пересекаются.

2. **Подход 2 (`book_space_exclude`) — непересекающиеся слоты одного `space_id = 4`:**

```text
 session |   locktype    |   relation    |       mode       | granted | tuple | blocked_by 
---------+---------------+---------------+------------------+---------+-------+------------
 T1_lock | relation      | space         | RowShareLock     | t       | -     | {}
 T1_lock | relation      | booking       | RowExclusiveLock | t       | -     | {}
 T1_lock | transactionid | -             | ExclusiveLock    | t       | -     | {}
 T2_lock | relation      | space         | RowShareLock     | t       | -     | {}
 T2_lock | relation      | booking       | RowExclusiveLock | t       | -     | {}
 T2_lock | transactionid | -             | ExclusiveLock    | t       | -     | {}
```

**Результат:** T2 завершилась за **`0.55 ms` без единого ожидания** (`blocked_by = {}`, все блокировки `granted = t`). Внешний ключ `fk_booking_space` берёт на строке `space` лишь совместимую блокировку `FOR KEY SHARE` (`RowShareLock` на уровне таблицы), не мешая параллельным вставкам в ту же комнату.

3. **Подход 2 (`book_space_exclude`) — пересекающийся слот `[10:00, 12:00)` vs `[11:00, 13:00)`:**

```text
 session |   locktype    |        relation         |       mode       | granted | tuple | blocked_by 
---------+---------------+-------------------------+------------------+---------+-------+------------
 T2_lock | relation      | booking                 | RowExclusiveLock | t       | -     | {2076}
 T2_lock | relation      | excl_booking_no_overlap | RowExclusiveLock | t       | -     | {2076}
 T2_lock | transactionid | -                       | ShareLock        | f       | -     | {2076}
```

Блокировка возникает **только** при фактическом пересечении интервалов в GiST-индексе: T2 ждёт `ShareLock` на `transactionid` T1 и сразу после `COMMIT` T1 получает `CONFLICT: слот уже занят (SQLSTATE 23P01)`.

#### Тест 3.3. Замер пропускной способности и задержек (8 потоков, разные слоты `MR-201`)

Запускались 8 постоянных параллельных сессий `psql`, бронирующих непересекающиеся часовые слоты одной популярной комнаты `space_id = 4` (`MR-201`):
- **Режим A (реалистичная транзакция):** 24 брони, в каждой транзакции после вставки выполняется `pg_sleep(0.05)` (50 ms — имитация расчёта стоимости, вставки позиций доп. услуг `booking_amenity` или инициализации платежа до `COMMIT`).
- **Режим B (чистые записи БД без задержек):** 100 броней без `pg_sleep`.

| Сценарий | Подход | Успешно | Общее время | Пропускная способность | Latency avg | Latency p50 | Latency p95 | Latency max | Ускорение |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Режим A** (8 потоков, 24 брони, 50 ms работы в tx) | Подход 1 (`FOR UPDATE` на `space`) | 24 / 24 | 1.342 s | 17.88 tx/s | 382.45 ms | 439.55 ms | 461.51 ms | 463.12 ms | 1.00× |
| **Режим A** (8 потоков, 24 брони, 50 ms работы в tx) | **Подход 2 (`EXCLUDE USING gist`)** | 24 / 24 | **0.162 s** | **147.83 tx/s** | **53.96 ms** | **53.95 ms** | **54.83 ms** | **55.07 ms** | **8.28×** |
| **Режим B** (8 потоков, 100 броней, без задержки) | Подход 1 (`FOR UPDATE` на `space`) | 100 / 100 | 0.039 s | 2 573.13 tx/s | 2.98 ms | 2.92 ms | 4.92 ms | 8.92 ms | 1.00× |
| **Режим B** (8 потоков, 100 броней, без задержки) | **Подход 2 (`EXCLUDE USING gist`)** | 100 / 100 | **0.021 s** | **4 730.60 tx/s** | **1.59 ms** | **1.44 ms** | **3.07 ms** | **3.33 ms** | **1.86×** |

**Интерпретация замеров:**
- В Режиме A Подход 1 полностью сериализует все 24 транзакции на одной строке `space_id = 4` (`24 × 50 ms ≈ 1.2 s` + накладные расходы = `1.342 s`, задержка `p95 = 461.5 ms`), тогда как Подход 2 выполняет 8 потоков параллельно (3 волны по ~54 ms = `0.162 s`, ускорение **8.28×**, снижение `p95` в **8.4×**).
- Даже в Режиме B без какой-либо дополнительной работы в транзакции Подход 2 почти вдвое быстрее (**1.86×**, `4 730 tx/s` против `2 573 tx/s`), так как отсутствует очередь на строковую блокировку `space` и дополнительный `SELECT` перед `INSERT`.

---

### 3.4 Итоговое сравнение подходов и рекомендация для «Coworking Hub»

| Критерий | Подход 1: `SELECT ... FROM space FOR UPDATE` + `EXISTS` + `INSERT` | Подход 2: `EXCLUDE USING gist` + обработка `SQLSTATE 23P01` |
| --- | --- | --- |
| **Уровень блокировок** | Исключительная строковая блокировка на `space` (`FOR UPDATE`), сериализует **все** бронирования одной комнаты независимо от времени слота. | Только `FOR KEY SHARE` на `space` (совместима между сессиями) + `RowExclusiveLock` на `booking`; ожидание возникает **только** при фактическом пересечении интервалов в GiST. |
| **Пропускная способность (разные слоты одной комнаты)** | Низкая под нагрузкой: деградирует до 1 транзакции за раз на комнату (`17.88 tx/s`, `p95 = 461.5 ms` в Режиме A). | Масштабируется линейно по числу потоков (`147.83 tx/s`, `p95 = 54.8 ms` — **в 8.28× выше** в Режиме A; **1.86×** без задержек). |
| **Поведение при гонке на один свободный слот** | Детерминированная сериализация в очереди без deadlock; требует `READ COMMITTED` для свежего снимка `EXISTS`. | В штатном случае `SQLSTATE 23P01`; при микросекундной одновременной вставке возможен `SQLSTATE 40P01` внутри проверки GiST — требуется retry или обработка `40P01`. |
| **Сложность кода** | Выше: требуется дисциплина блокировки `space` в **каждом** сценарии создания и переноса брони (`INSERT` и `UPDATE booking_period` / `status`). | Минимальная: правило описано один раз декларативно в DDL (`schema.sql`), приложение лишь транслирует `23P01` в HTTP `409 Conflict`. |
| **Защита от обхода** | **Низкая:** любой прямой `INSERT`/`UPDATE` из миграции, админки или нового сервиса, забывший взять `FOR UPDATE`, способен создать двойную бронь. | **Абсолютная:** обеспечивается движком PostgreSQL для любых клиентов, `INSERT` и `UPDATE` (включая продление брони и восстановление из `cancelled`). |
| **Накладные расходы на индекс** | Достаточно обычного B-tree индекса на `booking(space_id)`. | Требуется расширение `btree_gist` и частичный GiST-индекс `excl_booking_no_overlap`. |

#### Архитектурная рекомендация для «Coworking Hub»

В качестве **обязательного базового механизма** необходимо использовать **Подход 2 (`EXCLUDE USING gist` + обработка `SQLSTATE 23P01` в приложении с возвратом HTTP `409 Conflict` и коротким retry при `SQLSTATE 40P01`)**:
1. Ограничение `excl_booking_no_overlap` уже встроено в [schema.sql](../schema.sql) и гарантирует физическую невозможность двойной брони при любых точках входа (API, фоновые джобы, ручные правки).
2. Подход обеспечивает кратно более высокую пропускную способность для популярных переговорных (`8.28×` в тесте с 50 ms транзакционной логики), так как бронирования разных дат и часов одной комнаты не блокируют друг друга.
3. Пессимистическую блокировку строки `space` (`FOR UPDATE`) целесообразно применять точечно только в редких административных операциях (например, перевод помещения в статус `maintenance` с одновременной отменой будущих броней), но не в горячем пути пользовательского бронирования.

---

## Инструкция по воспроизведению

Все команды выполняются из корня репозитория при запущенном контейнере `course_db` (`docker compose up -d`).

1. **Подготовка чистого состояния БД и установка функций Практики 5:**
   ```bash
   docker compose exec -T db psql -U app -d coworking -v ON_ERROR_STOP=1 < schema.sql
   docker compose exec -T db psql -U app -d coworking -v ON_ERROR_STOP=1 < queries/02_constraints.sql
   docker compose exec -T db psql -U app -d coworking -v ON_ERROR_STOP=1 < queries/05_double_booking.sql
   ```
2. **Воспроизведение Части 1 (аномалии) и Части 2 (deadlock):**
   Откройте два терминала:
   ```bash
   # Терминал 1 (Сессия T1)
   docker compose exec db psql -U app -d coworking

   # Терминал 2 (Сессия T2)
   docker compose exec db psql -U app -d coworking
   ```
   Выполните шаги последовательно по комментариям из [queries/05_concurrency_anomalies.sql](../queries/05_concurrency_anomalies.sql) и [queries/05_deadlock.sql](../queries/05_deadlock.sql).
3. **Просмотр серверного лога deadlock:**
   ```bash
   docker compose logs db --tail=40
   ```
4. **Проверка функций защиты от двойной брони (Часть 3):**
   Выполните интерактивные тесты `Тест A`, `Тест B` и запрос `Тест C` (`pg_locks`) из комментариев в конце файла [queries/05_double_booking.sql](../queries/05_double_booking.sql).
