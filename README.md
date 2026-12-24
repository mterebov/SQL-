# Coworking Hub — система бронирования пространств и услуг сети коворкингов

Учебный проект по курсу **«SQL: моделирование и управление базами данных»** (ИТМО, магистратура, 1 семестр).

Предметная область — система управления и бронирования пространств сети коворкингов **«Coworking Hub»**: иерархия локаций (филиалы, этажи/зоны, рабочие места, переговорные и конференц-залы), учёт пользователей и их телефонов, бронирования с гарантией отсутствия пересечений по времени, дополнительные услуги и оборудование, а также платежи с детализацией по строкам чека.

## Навигация по практическим работам 1–6

> Практическая работа 3 соответствует Заданию 3 из Практики 1 («SQL vs NoSQL»), а Практическая работа 4 — Заданию 4 из Практики 1 («Настройка окружения PostgreSQL»).

| Практика | Содержание | Артефакты и разделы в репозитории |
|---|---|---|
| **Практика 1** | Требования и предметная область; выбор СУБД; SQL vs NoSQL; настройка PostgreSQL; smoke-тест | [docs/requirements.md](docs/requirements.md), [init.sql](init.sql), [queries/01_smoke.sql](queries/01_smoke.sql), разделы [«Выбор СУБД»](#выбор-субд), [«Smoke-тест»](#smoke-тест) |
| **Практика 2** | Концептуальная и логическая ER-модели (векторные SVG Crow's Foot со связями по полям, DBML, Mermaid); полная DDL-схема с ограничениями; проверка ограничений; анализ ключей; ответы к защите | [docs/er.md](docs/er.md), [docs/er_conceptual.svg](docs/er_conceptual.svg), [docs/er_logical.svg](docs/er_logical.svg), [docs/er.dbml](docs/er.dbml), [schema.sql](schema.sql), [queries/02_constraints.sql](queries/02_constraints.sql), разделы [«Ключи»](#ключи), [«Проверка ограничений (Практика 2)»](#проверка-ограничений-практика-2), [«Ответы на вопросы к защите (Практика 2)»](#ответы-на-вопросы-к-защите-практика-2) |
| **Практика 3** *(Задание 3 ПР 1)* | Сравнительный анализ SQL vs NoSQL на сценарии хранения журнала аудита бронирований | Раздел [«SQL vs NoSQL»](#sql-vs-nosql) |
| **Практика 4** *(Задание 4 ПР 1)* | Развёртывание и настройка воспроизводимого окружения PostgreSQL 16 + Adminer в Docker Compose | [docker-compose.yml](docker-compose.yml), [.env.example](.env.example), [init.sql](init.sql), раздел [«Настройка окружения и запуск»](#настройка-окружения-и-запуск) |
| **Практика 5** | Транзакции, уровни изоляции, deadlock и защита от двойной брони | [docs/concurrency.md](./docs/concurrency.md), [queries/05_concurrency_anomalies.sql](./queries/05_concurrency_anomalies.sql), [queries/05_deadlock.sql](./queries/05_deadlock.sql), [queries/05_double_booking.sql](./queries/05_double_booking.sql), раздел [«Транзакции и конкурентный доступ (Практика 5)»](#транзакции-и-конкурентный-доступ-практика-5) |
| **Практика 6** | Генерация 300k строк, `EXPLAIN (ANALYZE, BUFFERS)`, сравнение 6 индексов и партиционирование по месяцам | [docs/optimization.md](./docs/optimization.md), [queries/06_generate_data.sql](./queries/06_generate_data.sql), [queries/06_queries_and_indexes.sql](./queries/06_queries_and_indexes.sql), [queries/06_partitioning.sql](./queries/06_partitioning.sql), раздел [«Индексы, EXPLAIN ANALYZE и партиционирование (Практика 6)»](#индексы-explain-analyze-и-партиционирование-практика-6) |

---

## Структура репозитория

```text
.
├── .env.example              # Шаблон переменных окружения (логин, пароль, имя БД, порт)
├── .gitignore                # Исключение локального .env и служебных файлов
├── docker-compose.yml        # Стек PostgreSQL 16 + Adminer с healthcheck и named volume pgdata
├── init.sql                  # Стартовый каркас БД (3 таблицы) для Практики 1 / Практики 4
├── schema.sql                # Полная нормализованная DDL-схема (8 таблиц + ограничения) для Практики 2
├── README.md                 # Сводный отчёт, архитектурные обоснования, инструкции и логи проверок
├── docs/
│   ├── requirements.md       # Требования, роли, 6 сценариев, сущности, 8 бизнес-правил, OLTP/OLAP, NFR
│   ├── er.md                 # Концептуальная и логическая ER-модели, спецификация полей и обоснование решений
│   ├── er_conceptual.svg     # Векторная концептуальная ER-диаграмма (6 сущностей, Crow's Foot)
│   ├── er_logical.svg        # Векторная логическая ER-диаграмма (8 таблиц, 9 связей строго по полям)
│   ├── er.dbml               # Исходник логической схемы в формате DBML для dbdiagram.io
│   ├── concurrency.md        # Отчёт ПР 5: аномалии изоляции (MVCC/SSI), deadlock, защита от двойной брони
│   └── optimization.md       # Отчёт ПР 6: 300k строк, EXPLAIN ANALYZE, 6 индексов и партиционирование
└── queries/
    ├── 01_smoke.sql                  # Smoke-тест каркасной БД (SELECT version, вставки, SELECT, негативный FK-тест)
    ├── 02_constraints.sql            # Автотесты всех ограничений schema.sql (73 проверки: PK, UK, FK, CHECK, EXCLUDE)
    ├── 05_concurrency_anomalies.sql  # Пошаговые сценарии аномалий (Non-repeatable, Phantom, Lost update, Write skew)
    ├── 05_deadlock.sql               # Воспроизведение взаимоблокировки и исправление каноническим ORDER BY ... FOR UPDATE
    ├── 05_double_booking.sql         # Функции book_space_pessimistic и book_space_exclude, тесты гонки и pg_locks
    ├── 06_generate_data.sql          # Детерминированная генерация 300 000 броней (generate_series) + VACUUM ANALYZE
    ├── 06_queries_and_indexes.sql    # Бейслайн ДО, сравнение 6 вариантов индексов, антипример низкой селективности
    └── 06_partitioning.sql           # Партиционирование booking_part по месяцам (14 партиций), pruning и антипаттерн date_trunc
```

*(Локальный файл `.env` создаётся из `.env.example` перед запуском и не отслеживается Git.)*

---

## Выбор СУБД

*(Практика 1, Задание 2)*

Сравнение реляционных СУБД по 6 критериям применительно к требованиям [docs/requirements.md](docs/requirements.md):

| Критерий | PostgreSQL 16 | MySQL 8.4 | SQL Server 2022 / Oracle 23ai |
|---|---|---|---|
| **1. Модель данных и поддержка JSONB** | Объектно-реляционная; богатые типы (`TSTZRANGE`, массивы, `NUMERIC`, `UUID`); бинарный `JSONB` с GIN-индексами (`jsonb_path_ops`) и SQL/JSON | Реляционная; нет нативных диапазонных типов; тип `JSON` с функциональными и multi-valued индексами (уступает `JSONB` + GIN по гибкости и скорости сложных запросов) | Реляционная; `JSON` в SQL Server хранится как `NVARCHAR` (ограниченная индексация), в Oracle 23ai — бинарный `JSON` и JSON Relational Duality Views; нативного `TSTZRANGE` нет |
| **2. Транзакции и уровни изоляции (MVCC)** | Полноценный MVCC (читатели не блокируют писателей), 3 уровня изоляции включая истинный `SERIALIZABLE` (SSI — Serializable Snapshot Isolation) | MVCC в движке InnoDB; все 4 уровня стандарта (`REPEATABLE READ` по умолчанию с gap-блокировками); `SERIALIZABLE` реализуется через блокировки чтения | MVCC через RCSI/Snapshot (SQL Server) и undo-сегменты (Oracle); надёжные ACID-транзакции и богатые механизмы управления конкуренцией |
| **3. Ограничения целостности (FK, CHECK, exclusion)** | Полная поддержка `PK`, `UNIQUE`, `FK`, `CHECK`, **частичных уникальных индексов** и **ограничений исключения (`EXCLUDE USING gist`)** | `PK`, `UNIQUE`, `FK`, `CHECK` (с 8.0.16); **нет** `EXCLUDE`-ограничений и частичных индексов (непересечение броней приходится делать триггерами/блокировками) | `PK`, `UNIQUE`, `FK`, `CHECK`, фильтруемые/функциональные индексы; **нет** декларативных `EXCLUDE`-ограничений для интервалов (требуются триггеры или сериализация) |
| **4. RLS и безопасность** | Встроенный **Row-Level Security (RLS)** (`CREATE POLICY`), гранулярный RBAC, `SCRAM-SHA-256`, TLS, аудит (`pgaudit`) | Гранулярный RBAC, TLS; **встроенного RLS нет** (изоляцию строк приходится эмулировать через `VIEW` или слой приложения) | Встроенный RLS (SQL Server RLS, Oracle VPD/OLS), TDE, развитый корпоративный аудит |
| **5. Экосистема и инструменты (`EXPLAIN`, `pg_stat_statements`)** | `EXPLAIN (ANALYZE, BUFFERS)`, `pg_stat_statements`, `auto_explain`, `btree_gist`, `pgBackRest`/`WAL-G`, `Patroni`, `PgBouncer`, `psql` | `EXPLAIN ANALYZE`, Performance Schema, `sys`-схема, `ProxySQL`, богатая экосистема, но слабее расширяемость типов и индексов | Мощные профилировщики (Query Store, SSMS, Oracle AWR/ASH), но экосистема привязана к проприетарным инструментам вендора |
| **6. Стоимость / облако** | Полностью бесплатная открытая лицензия (PostgreSQL License); минимальный TCO; доступна как managed-сервис во всех облаках (Yandex Cloud, AWS RDS, GCP, Azure) | Бесплатная Community Edition (GPLv2), часть enterprise-функций (аудит, пул потоков) только в платной Enterprise Edition; широкая поддержка в облаках | Высокая стоимость коммерческих лицензий (по ядрам/пользователям) и вендор-лок; бесплатные Express/Free-редакции жёстко ограничены по ресурсам |

### Вывод

Для системы **«Coworking Hub»** выбрана **PostgreSQL 16**. Ключевым техническим преимуществом является декларативный запрет пересечения активных бронирований одного пространства через `EXCLUDE USING gist (space_id WITH =, booking_period WITH &&) WHERE (status IN ('pending', 'confirmed', 'checked_in'))` на типе `TSTZRANGE` — это устраняет состояние гонки при параллельном бронировании и продлении на уровне ядра СУБД (бизнес-правило `BR-1` и сценарии 1, 4 в [docs/requirements.md](docs/requirements.md)). PostgreSQL также нативно закрывает остальные требования проекта: частичные уникальные индексы (`uq_user_phone_primary` для `BR-2`), строгую ACID-целостность расчётов (`payment` / `payment_item`), встроенный **Row-Level Security (RLS)** для изоляции данных резидентов (`member`) от других пользователей и бинарный `JSONB` с GIN-индексами для хранения журнала событий аудита. Наконец, открытая лицензия без ограничений по ресурсам и развитая инфраструктура резервного копирования и отказоустойчивости (`pgBackRest`/PITR, `Patroni`, `pg_stat_statements`) обеспечивают целевые показатели SLA 99.9%, RPO ≤ 5 мин и RTO ≤ 15–30 мин при минимальной стоимости владения.

---

## SQL vs NoSQL

*(Практика 1, Задание 3 / Практика 3)*

**Рассматриваемый сценарий:** хранение событий логирования (аудита) жизненного цикла бронирований и платежей (`booking_created`, `payment_attempted`, `booking_confirmed`, `check_in`, `booking_cancelled`, `refund_issued`) с переменной структурой деталей события `payload` (параметры шлюза, причина отмены, перенос слота, IP/источник операции и др.).

### Какие запросы нужны

1. **Полная хронология конкретного бронирования** (карточка разбора инцидента в панели `staff`/`admin`): выборка всех событий по `booking_id` (или `booking_code`) с сортировкой по `occurred_at ASC`.
2. **Фильтрация событий по типу и временному окну** (контроль оплат и возвратов): все события `event_type IN ('payment_attempted', 'refund_issued')` за интервал `[from_ts, to_ts)` с привязкой к филиалу и сумме платежа.
3. **Поиск по полуструктурированным деталям `payload`**: поиск события по внешнему идентификатору шлюза `payload->>'external_tx_id' = :tx_id` или по коду причины отмены `payload @> '{"reason_code": "maintenance_outage"}'`.
4. **Аудит действий сотрудника за смену**: все события, инициированные `actor_user_id = :staff_id` за выбранную дату (кто оформил `check-in`, перенёс или отменил бронь).
5. **Аналитика воронки и отказов за месяц**: подсчёт переходов `booking_created` → `booking_confirmed` → `check_in` и доли `booking_cancelled` / `expired` в разрезе филиалов и типов помещений.

### Нужны ли JOIN и транзакции

- **Транзакции обязательны.** Смена статуса бронирования (`UPDATE booking SET status = ...`) или фиксация платежа (`UPDATE payment SET status = 'paid', paid_at = now()`) и запись соответствующего события аудита должны выполняться **атомарно в одной ACID-транзакции**. При хранении аудита в отдельной NoSQL-СУБД простая транзакция невозможна: придётся реализовывать паттерн *Transactional Outbox* и асинхронную доставку с риском расхождения или задержки появления данных аудита.
- **JOIN востребованы.** Для оперативного разбора возвратов и жалоб клиентов (запросы 1, 2, 5) журнал событий соединяется с `booking`, `space` (для группировки по филиалу), `payment` и `app_user` (актуальные ФИО и роль инициатора). В документной БД это вынуждает либо дублировать контекст в каждом событии (устаревающие денормализованные копии), либо выполнять многошаговые выборки на уровне приложения.

### Схема в реляционном варианте (PostgreSQL 16 + `JSONB`)

```sql
CREATE TABLE booking_event (
    event_id      BIGSERIAL   PRIMARY KEY,
    booking_id    BIGINT      NOT NULL REFERENCES booking(booking_id) ON DELETE RESTRICT,
    actor_user_id BIGINT      NULL     REFERENCES app_user(user_id)   ON DELETE SET NULL,
    event_type    TEXT        NOT NULL CHECK (event_type IN (
                      'booking_created', 'payment_attempted', 'booking_confirmed',
                      'check_in', 'booking_cancelled', 'booking_expired', 'refund_issued'
                  )),
    occurred_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
    payload       JSONB       NOT NULL DEFAULT '{}'::jsonb
);

-- Быстрая хронология событий по бронированию и выборка по типу за период
CREATE INDEX idx_booking_event_booking_time ON booking_event (booking_id, occurred_at);
CREATE INDEX idx_booking_event_type_time    ON booking_event (event_type, occurred_at DESC);
CREATE INDEX idx_booking_event_actor_time   ON booking_event (actor_user_id, occurred_at DESC)
    WHERE actor_user_id IS NOT NULL;
-- Поиск по произвольным ключам внутри JSONB (оператор @>)
CREATE INDEX idx_booking_event_payload_gin  ON booking_event USING gin (payload jsonb_path_ops);
```

При росте таблицы свыше нескольких десятков миллионов строк `booking_event` переводится на декларативное партиционирование PostgreSQL `PARTITION BY RANGE (occurred_at)` по месяцам (с включением `occurred_at` в первичный ключ `(event_id, occurred_at)`) для мгновенной архивации и отсоединения старых партиций (`DETACH PARTITION`).

### Схема в документном варианте (MongoDB, коллекция `booking_events`)

```json
{
  "_id": "ObjectId('692f1a8c3b9c4e0012a4f901')",
  "booking_id": 1042,
  "booking_code": "BK-2026-0042",
  "space": {
    "space_id": 5,
    "code": "MSK-F2-MR01",
    "branch_code": "MSK-MAIN"
  },
  "actor": {
    "user_id": 2,
    "role": "staff",
    "email": "staff.anna@coworking.ru"
  },
  "event_type": "refund_issued",
  "occurred_at": "2026-12-10T11:45:12.310Z",
  "payload": {
    "external_tx_id": "TX-2026-99812",
    "amount": 3000.00,
    "currency": "RUB",
    "reason_code": "cancelled_within_free_window",
    "gateway_response": {
      "provider": "yookassa",
      "refund_id": "rf_88412"
    }
  }
}
```

Рекомендуемые индексы коллекции `booking_events`:
- `{ booking_id: 1, occurred_at: 1 }` — хронология бронирования;
- `{ event_type: 1, occurred_at: -1 }` — выборки по типу события за период;
- `{ "actor.user_id": 1, occurred_at: -1 }` — аудит действий сотрудника;
- `{ "payload.external_tx_id": 1 }` (partial filter expression по наличию поля) — поиск по транзакции шлюза;
- `{ occurred_at: 1 }` с `expireAfterSeconds` — опциональный TTL-индекс для автоматического истечения технических логов (не применим к финансовому аудиту, где требуется долгосрочное хранение).

### Вывод

На горизонте 1–3 лет для «Coworking Hub» выбран **гибридный реляционный вариант в PostgreSQL 16 (`booking_event` с полем `JSONB`)**. По расчётам из [docs/requirements.md](docs/requirements.md) ожидаемый поток аудита составляет ~1.5–10 млн событий за 3 года (~5–10 тыс. записей/сутки) — такой объём с запасом обслуживается PostgreSQL с партиционированием по `occurred_at`. Это решение сохраняет ссылочную целостность (`FK` на `booking` и `app_user`), атомарную фиксацию бизнес-операции и события аудита в одной ACID-транзакции, простые `JOIN` для расследований и гибкость схемы `payload` через `JSONB`, избавляя проект от усложнения эксплуатации (вторая СУБД, Transactional Outbox, мониторинг репликации). Вынос журнала в отдельный документный или колоночный кластер (MongoDB / ClickHouse) становится оправданным только при масштабе **свыше ~100 млн событий в месяц**, когда интенсивная запись телеметрии начинает конкурировать с OLTP-ядром за диск, буферный кэш и WAL.

---

## Ключи

*(Практика 2, Часть 4)*

### Общие аргументы

- **За суррогатный ключ (`BIGSERIAL` / `UUID`):**
  1. *Неизменяемость:* не зависит от бизнес-атрибутов, поэтому смена email, артикула или кода комнаты не требует каскадного обновления внешних ключей в миллионах связанных строк.
  2. *Компактность и эффективность индексов:* фиксированный 8-байтный `BIGINT` минимизирует размер вторичных и составных индексов (B-tree, GiST), снижает фрагментацию страниц при монотонной вставке и ускоряет `JOIN`.
- **За естественный ключ (`email`, `code`, `sku` и составные ключи):**
  1. *Отсутствие лишнего столбца и индекса:* бизнес-идентификатор сам гарантирует уникальность сущности без дополнительного `UNIQUE`-индекса поверх суррогатного PK.
  2. *Самодостаточность в запросах и дочерних таблицах:* значение ключа несёт предметный смысл и в ряде запросов позволяет обойтись без дополнительного `JOIN` к родительской таблице.

### Детальный разбор на двух сущностях проекта

#### 1. Сущность `app_user` (`user_id BIGSERIAL` PK + `email TEXT` UNIQUE `uq_app_user_email`)
- **Почему выбран суррогатный PK:** `email` является изменяемым бизнес-атрибутом (пользователь меняет почту, компания-резидент меняет корпоративный домен, либо запись обезличивается по 152-ФЗ).
- **Что произойдёт при изменении естественного ключа `email`:** если бы `email` был первичным ключом, обновление одного адреса потребовало бы `ON UPDATE CASCADE` по всем дочерним таблицам (`booking.user_id`, `booking.checked_in_by`, `user_phone.user_id`), что блокирует строки в активных бронированиях и порождает каскадную запись в WAL. С суррогатным `user_id` смена адреса сводится к `UPDATE` одной строки в `app_user`.
- **Влияние на FK и индексы:** на `app_user` ссылаются три внешних ключа (`fk_user_phone_user`, `fk_booking_user`, `fk_booking_checked_in_by`), два из которых индексированы в крупнейшей таблице `booking` (`idx_booking_user_id`, `idx_booking_checked_in_by`). Использование 8-байтного `BIGINT` вместо строки `TEXT` (~25–40 байт) уменьшает размер ключей в дочерних таблицах и B-tree индексах в 3–5 раз и исключает page splits при вставке новых пользователей (в отличие от хаотичного алфавитного порядка `email`). При этом естественный ключ защищён отдельным ограничением `uq_app_user_email`.

#### 2. Сущность `space` (`space_id BIGSERIAL` PK + `code TEXT` UNIQUE `uq_space_code`)
- **Почему выбран суррогатный PK:** коды помещений (например, `MSK-F2-A101`) отражают планировку и нумерацию этажей. При перепланировке, объединении переговорных или переименовании зон код меняется, тогда как сама учётная единица и её финансовая история должны сохраняться.
- **Что произойдёт при смене `code`:** при использовании `code` как PK перенумерация филиала или этажа вызвала бы каскадное обновление рекурсивной ссылки `space.parent_space_id` (`fk_space_parent`) по всему поддереву и всех исторических записей в `booking` (`fk_booking_space`). С суррогатным `space_id` переименование обновляет единственную запись в `space`.
- **Влияние на FK и GiST-индекс:** `space_id` участвует не только в B-tree индексах (`idx_space_parent_space_id`, `idx_booking_space_id`), но и в критическом для OLTP составном GiST-индексе ограничения **`excl_booking_no_overlap (space_id WITH =, booking_period WITH &&)`**. Хранение `BIGINT` вместо переменной строки `TEXT` в узлах GiST-дерева существенно повышает плотность страниц (fan-out), ускоряет проверку пересечений при каждом бронировании и гарантирует, что смена кода комнаты никогда не приведёт к перестройке GiST-индекса на миллионах строк `booking`.

### Итоговая стратегия ключей в «Coworking Hub»

- **Суррогатный `BIGSERIAL` PK + естественный альтернативный ключ (`UNIQUE`)** — для всех 5 сильных сущностей, на которые ссылаются внешние ключи или которые имеют изменяемые/внешние бизнес-идентификаторы: `app_user` (`user_id` / `email`), `space` (`space_id` / `code`), `booking` (`booking_id` / `booking_code`), `amenity` (`amenity_id` / `sku`), `payment` (`payment_id` / `external_tx_id`).
- **Составной естественный / идентифицирующий PK** — для слабых сущностей и таблицы-связки M:N, не имеющих собственных дочерних таблиц: `user_phone(user_id, phone)`, `booking_amenity(booking_id, amenity_id)`, `payment_item(payment_id, item_no)`. Такой выбор напрямую выражает бизнес-уникальность пары и избавляет от избыточного суррогатного столбца и второго индекса.

---

## Настройка окружения и запуск

*(Практика 1, Задание 4 / Практика 4)*

Требуется установленный Docker с плагином `docker compose`.

### 1. Подготовка переменных окружения и запуск контейнеров

```bash
cp .env.example .env
docker compose up -d
docker compose ps
```

При первом старте на пустом volume `pgdata` PostgreSQL автоматически выполняет [init.sql](init.sql) (смонтирован в `/docker-entrypoint-initdb.d/10_init.sql:ro`) и создаёт стартовый каркас из 3 таблиц (`app_user`, `space`, `booking`).

### 2. Подключение к PostgreSQL

- **Через `psql` внутри контейнера:**
  ```bash
  docker compose exec db psql -U app -d coworking
  ```
- **Через веб-интерфейс Adminer:** открыть `http://localhost:8080` и указать:
  - Движок: `PostgreSQL`
  - Сервер: `db`
  - Пользователь: `app` *(значение `POSTGRES_USER` из `.env`)*
  - Пароль: `app` *(значение `POSTGRES_PASSWORD` из `.env`)*
  - База данных: `coworking` *(значение `POSTGRES_DB` из `.env`)*

### 3. Прогон smoke-теста (Практика 1) и развёртывание полной схемы (Практика 2)

```bash
# Smoke-тест каркасной схемы из init.sql (выполняется на свежеинициализированной БД)
docker compose exec -T db psql -U app -d coworking < queries/01_smoke.sql

# Применение полной DDL-схемы Практики 2 (8 таблиц, btree_gist, все ограничения)
docker compose exec -T db psql -U app -d coworking -v ON_ERROR_STOP=1 < schema.sql

# Запуск автотестов всех ограничений (73 проверки)
docker compose exec -T db psql -U app -d coworking -v ON_ERROR_STOP=1 < queries/02_constraints.sql
```

### Решение частых проблем

- **Порт `5432` уже занят локальным PostgreSQL:** измените `POSTGRES_PORT=5433` в `.env` (аналогично при конфликте `8080` задайте `ADMINER_PORT=8081`) и выполните `docker compose up -d`.
- **Изменения в `init.sql` не применяются после перезапуска:** скрипты из `/docker-entrypoint-initdb.d/` запускаются только при инициализации пустого каталога данных. Для полного пересоздания volume выполните:
  ```bash
  docker compose down -v && docker compose up -d
  ```
- **Повторное применение `schema.sql`:** пересоздавать volume не требуется — `schema.sql` идемпотентно пересоздаёт все 8 таблиц в рамках одной транзакции (`BEGIN; ... DROP TABLE IF EXISTS ... CASCADE; ... COMMIT;`).

---

## Smoke-тест

*(Практика 1, Задание 5)*

Ниже приведены реальные логи выполнения на локальном стенде **PostgreSQL 16.14** в Docker.

### Состояние сервисов (`docker compose ps`)

```text
NAME            IMAGE            COMMAND                  SERVICE   CREATED          STATUS                    PORTS
course_db       postgres:16      "docker-entrypoint.s…"   db        22 seconds ago   Up 21 seconds (healthy)   0.0.0.0:5432->5432/tcp, [::]:5432->5432/tcp
sql-adminer-1   adminer:latest   "entrypoint.sh docke…"   adminer   21 seconds ago   Up 15 seconds             0.0.0.0:8080->8080/tcp, [::]:8080->8080/tcp
```

### Таблицы после автоматического выполнения `init.sql` (`\dt`)

```text
         List of relations
 Schema |   Name   | Type  | Owner 
--------+----------+-------+-------
 public | app_user | table | app
 public | booking  | table | app
 public | space    | table | app
(3 rows)
```

### Выполнение `queries/01_smoke.sql`

```text
                                                          version                                                           
----------------------------------------------------------------------------------------------------------------------------
 PostgreSQL 16.14 (Debian 16.14-1.pgdg13+1) on aarch64-unknown-linux-gnu, compiled by gcc (Debian 14.2.0-19) 14.2.0, 64-bit
(1 row)

INSERT 0 2
INSERT 0 1
INSERT 0 1
 space_id |  code  |        name         | capacity | hourly_rate 
----------+--------+---------------------+----------+-------------
        1 | MR-101 | Переговорная «Нева» |        6 |     1500.00
        2 | DS-201 | Рабочее место #201  |        1 |      350.00
(2 rows)

 user_id |          email           |  full_name  |  role  |          created_at           
---------+--------------------------+-------------+--------+-------------------------------
       1 | ivan.petrov@coworking.ru | Иван Петров | member | 2026-12-02 18:18:29.679794+00
(1 row)

 booking_id | space_id | user_id |       starts_at        |        ends_at         |  status   |          created_at           
------------+----------+---------+------------------------+------------------------+-----------+-------------------------------
          1 |        1 |       1 | 2026-12-10 07:00:00+00 | 2026-12-10 09:00:00+00 | confirmed | 2026-12-02 18:18:29.680187+00
(1 row)
```

### Негативный тест внешнего ключа (вставка бронирования с несуществующим `space_id = 999999`)

```text
ERROR:  insert or update on table "booking" violates foreign key constraint "booking_space_id_fkey"
DETAIL:  Key (space_id)=(999999) is not present in table "space".
```

---

## Проверка ограничений (Практика 2)

Полная схема из [schema.sql](schema.sql) разворачивает 8 таблиц (`app_user`, `user_phone`, `space`, `booking`, `amenity`, `booking_amenity`, `payment`, `payment_item`), расширение `btree_gist` и все именованные ограничения целостности:

```bash
docker compose exec -T db psql -U app -d coworking -v ON_ERROR_STOP=1 < schema.sql
docker compose exec -T db psql -U app -d coworking -v ON_ERROR_STOP=1 < queries/02_constraints.sql
```

**Результат прогона [queries/02_constraints.sql](queries/02_constraints.sql): `73/73 PASS` (100% покрытие ограничений)** — протестированы позитивные вставки (включая смежные интервалы `[10:00, 12:00)` и `[12:00, 14:00)` и пересечение активной брони с `cancelled`/`expired`), каскады `ON DELETE CASCADE`, обнуление `ON DELETE SET NULL`, запреты `ON DELETE RESTRICT`, а также все `PK`, `UNIQUE`, частичный уникальный индекс, `NOT NULL`, `CHECK` и `EXCLUDE USING gist`.

### Репрезентативный срез вывода `psql`

```text
-- Таблицы после применения schema.sql (\dt):
            List of relations
 Schema |      Name       | Type  | Owner 
--------+-----------------+-------+-------
 public | amenity         | table | app
 public | app_user        | table | app
 public | booking         | table | app
 public | booking_amenity | table | app
 public | payment         | table | app
 public | payment_item    | table | app
 public | space           | table | app
 public | user_phone      | table | app
(8 rows)

-- Позитивные вставки и проверка ON DELETE CASCADE / SET NULL:
TRUNCATE TABLE
INSERT 0 5
INSERT 0 4
...
INSERT 0 4
NOTICE:  PASS [fk_user_phone_user ON DELETE CASCADE] -> дочерние телефоны удалены
NOTICE:  PASS [fk_booking_checked_in_by ON DELETE SET NULL] -> checked_in_by обнулён, бронь сохранена
NOTICE:  PASS [fk_booking_amenity_booking ON DELETE CASCADE] -> состав доп. услуг удалён
NOTICE:  PASS [fk_payment_item_payment ON DELETE CASCADE] -> строки чека удалены

-- Ключевые негативные проверки (частичный индекс, иерархия, RESTRICT, интервалы и EXCLUDE):
NOTICE:  PASS [uq_user_phone_primary] -> duplicate key value violates unique constraint "uq_user_phone_primary"
NOTICE:  PASS [fk_space_parent ON DELETE RESTRICT] -> update or delete on table "space" violates foreign key constraint "fk_space_parent" on table "space"
NOTICE:  PASS [chk_space_not_self_parent] -> new row for relation "space" violates check constraint "chk_space_not_self_parent"
NOTICE:  PASS [chk_space_bookable_capacity] -> new row for relation "space" violates check constraint "chk_space_bookable_capacity"
NOTICE:  PASS [fk_booking_space ON DELETE RESTRICT] -> update or delete on table "space" violates foreign key constraint "fk_booking_space" on table "booking"
NOTICE:  PASS [fk_booking_user ON DELETE RESTRICT] -> update or delete on table "app_user" violates foreign key constraint "fk_booking_user" on table "booking"
NOTICE:  PASS [chk_booking_period_valid empty] -> new row for relation "booking" violates check constraint "chk_booking_period_valid"
NOTICE:  PASS [chk_booking_period_valid closed] -> new row for relation "booking" violates check constraint "chk_booking_period_valid"
NOTICE:  PASS [chk_booking_period_valid unbounded] -> new row for relation "booking" violates check constraint "chk_booking_period_valid"
NOTICE:  PASS [excl_booking_no_overlap] -> conflicting key value violates exclusion constraint "excl_booking_no_overlap"
NOTICE:  PASS [fk_booking_amenity_amenity ON DELETE RESTRICT] -> update or delete on table "amenity" violates foreign key constraint "fk_booking_amenity_amenity" on table "booking_amenity"
NOTICE:  PASS [fk_payment_booking ON DELETE RESTRICT] -> update or delete on table "booking" violates foreign key constraint "fk_payment_booking" on table "payment"
NOTICE:  PASS [chk_payment_paid_at_consistency] -> new row for relation "payment" violates check constraint "chk_payment_paid_at_consistency"

-- Контрольное состояние таблиц после завершения всех 73 проверок:
   table_name    | row_count 
-----------------+-----------
 app_user        |         5
 user_phone      |         4
 space           |         5
 booking         |         5
 amenity         |         3
 booking_amenity |         3
 payment         |         2
 payment_item    |         4
(8 rows)
```

---

## Ответы на вопросы к защите (Практика 2)

### 1. Какое ограничение оказалось сложнее всего сформулировать?

Наиболее сложной оказалась связка **`excl_booking_no_overlap`** и **`chk_booking_period_valid`** в таблице `booking`. В стартовом каркасе `init.sql` время хранилось двумя столбцами (`starts_at`, `ends_at`), что не позволяло декларативно исключить пересечение интервалов без триггеров и риска состояния гонки при конкурентных вставках. Для надёжного решения на уровне СУБД потребовалось совместить четыре элемента:
1. заменить пару столбцов на тип диапазона `TSTZRANGE`;
2. зафиксировать в `chk_booking_period_valid` строгую полуоткрытую форму `[starts_at, ends_at)` (`NOT isempty`, конечные `lower`/`upper`, `lower_inc`, `NOT upper_inc`), чтобы смежные брони `[10:00, 12:00)` и `[12:00, 14:00)` стыковались без конфликта, а закрытые или бесконечные диапазоны отклонялись;
3. подключить расширение `btree_gist` для объединения оператора равенства `space_id WITH =` и оператора пересечения `booking_period WITH &&` в одном GiST-индексе;
4. добавить частичный предикат `WHERE (status IN ('pending', 'confirmed', 'checked_in'))`, чтобы отменённые (`cancelled`), истекшие (`expired`) и завершённые (`completed`) брони не блокировали повторную сдачу слота.

### 2. Где пришлось выбирать между «строго» и «гибко»?

- **`space.capacity` (nullable против `NOT NULL`):** для бронируемых комнат и рабочих мест вместимость обязательна, но для контейнерных узлов иерархии (`branch`, `zone`) её часто не задают. Компромисс — `capacity NULL` в сочетании с `chk_space_capacity (capacity IS NULL OR capacity > 0)` и условной проверкой `chk_space_bookable_capacity (NOT is_bookable OR capacity IS NOT NULL)`.
- **`booking_amenity.unit_price_at_booking` (снимок цены против строгой нормализации):** в строго нормализованной модели цена берётся только из `amenity.unit_price`, но тогда любое обновление прайс-листа искажало бы историческую стоимость прошлых броней. Выбрана контролируемая фиксация цены на момент заказа.
- **`booking.checked_in_by` (`ON DELETE SET NULL`) против `booking.user_id` (`ON DELETE RESTRICT`):** клиентская и финансовая история защищена жёстким `RESTRICT`, тогда как ссылка на сотрудника ресепшн допускает `SET NULL`, чтобы удаление служебной учётной записи не ломало целостность архивных броней.
- **`booking_event.payload` (`JSONB` против жёстких таблиц под каждый тип события):** базовые атрибуты аудита (`booking_id`, `actor_user_id`, `event_type`, `occurred_at`) строго типизированы и связаны внешними ключами, а разнородные детали событий оставлены в `JSONB`, избегая создания десятка узкоспециализированных таблиц.

---

## Транзакции и конкурентный доступ (Практика 5)

Полный разбор, таблицы пошаговых сессий `T1`/`T2`, серверные логи и срезы `pg_locks` приведены в [docs/concurrency.md](./docs/concurrency.md). Все эксперименты выполнены на `PostgreSQL 16.14` (`default_transaction_isolation = read committed`, `deadlock_timeout = 1s`).

### Ключевые итоги

- **Матрица аномалий в PostgreSQL 16 (MVCC + SSI):**
  - **Dirty Read** невозможна ни на одном уровне изоляции (`READ UNCOMMITTED` в PostgreSQL эквивалентен `READ COMMITTED`; проверено на незафиксированном `hourly_rate = 9999.00`).
  - **Non-repeatable Read** (`1800.00 → 2200.00`), **Phantom Read** (`4 → 5` броней) и **Lost Update** (read-modify-write в приложении: `2100.00` вместо `2300.00`; при атомарном `UPDATE ... + delta` потерю предотвращает `EvalPlanQual`) воспроизведены на `READ COMMITTED` и **исчезают уже на `REPEATABLE READ`** (`Snapshot Isolation`, при конфликте обновления возвращается `SQLSTATE 40001`).
  - **Write Skew** (конкурентная деактивация последних двух `staff`/`admin` `user_id = 3, 4` → `0` активных сотрудников) воспроизведена на `REPEATABLE READ` и устраняется **только на `SERIALIZABLE`** (механизм SSI, `SQLSTATE 40001`).
- **Реальный deadlock и исправление:**
  - Обновление `space_id = 4` и `space_id = 5` двумя транзакциями в обратном порядке привело к взаимоблокировке через `1.005 s`: процесс `PID 1886` (`XID 2459`) откачен с `ERROR: 40P01: deadlock detected` (`ShareLock` на `XID 2460`, заблокирован `PID 1893`), выжившая транзакция T2 завершилась `COMMIT`.
  - Введение канонического порядка блокировок `SELECT ... FROM space WHERE space_id IN (4, 5) ORDER BY space_id FOR UPDATE` (в сочетании с коротким retry на `40P01`/`40001` в приложении) полностью устранило взаимоблокировку даже при удержании `1.2 s > deadlock_timeout` (обе транзакции успешно зафиксировались: `MR-201 = 2000.00`, `DS-205 = 600.00`).
- **Защита от двойного бронирования (`FOR UPDATE` на `space` vs `EXCLUDE USING gist`):**
  - На одном и том же слоте (`MR-201`, 2 и 10 конкурентных потоков) оба подхода строго вставляют ровно **1** бронь, остальные получают `CONFLICT` (наивный `SELECT ... FROM booking ... FOR UPDATE` на свободном слоте не работает из-за гонки TOCTOU; в клиентском коде для GiST необходимо перехватывать `23P01` → HTTP `409 Conflict` и делать retry на микросекундный `40P01`).
  - На **разных непересекающихся слотах** одной комнаты `MR-201` (8 потоков, 24 брони с `50 ms` транзакционной работы) пессимистическая блокировка `FOR UPDATE` сериализует запросы на строке `space` (`17.88 tx/s`, `1.342 s`, `p95 = 461.51 ms`), тогда как декларативный `EXCLUDE USING gist` берёт на `space` лишь совместимый `FOR KEY SHARE` (`blocked_by = {}`) и достигает **`147.83 tx/s` (`0.162 s`, `p95 = 54.83 ms`) — ускорение 8.28×** (снижение `p95` в **8.4×**); в режиме без задержек (100 броней) — **`4 730.60` vs `2 573.13 tx/s` (1.86×)**.

### Воспроизведение (Практика 5)

```bash
# Подготовка чистого состояния БД и установка функций book_space_pessimistic / book_space_exclude
docker compose exec -T db psql -U app -d coworking -v ON_ERROR_STOP=1 < schema.sql
docker compose exec -T db psql -U app -d coworking -v ON_ERROR_STOP=1 < queries/02_constraints.sql
docker compose exec -T db psql -U app -d coworking -v ON_ERROR_STOP=1 < queries/05_double_booking.sql

# Интерактивные сценарии для двух терминалов psql (T1 и T2):
#   queries/05_concurrency_anomalies.sql, queries/05_deadlock.sql, тесты A/B/C в queries/05_double_booking.sql
docker compose exec db psql -U app -d coworking
docker compose logs db --tail=40   # просмотр серверного лога deadlock
```

---

## Индексы, EXPLAIN ANALYZE и партиционирование (Практика 6)

Полный отчёт с планами `EXPLAIN (ANALYZE, BUFFERS)`, паспортом всех 6 индексов и разбором механизмов планировщика приведён в [docs/optimization.md](./docs/optimization.md). Эксперимент проведён на **300 000** детерминированно сгенерированных бронированиях (`5 000` пользователей, `100` комнат, 13 месяцев `2025-01 .. 2026-01`, куча `36 MB` / `4 616` страниц, физическая корреляция `1.0000`, генерация + `VACUUM ANALYZE` за `3.21 с`; распределение статусов: `completed` — 75%, `pending` — 1%).

### Сводная таблица «ДО / ПОСЛЕ» (прогретый кэш, `shared read = 0`)

| Запрос | Режим / индекс (размер) | План сканирования | Exec (ms) | Ускорение | Buffers (`hit`) | Снижение I/O | Ключевая деталь |
|---|---|---|---:|---:|---:|---:|---|
| **Q1a** (неделя, `&&`) | ДО (`schema.sql`) | `Parallel Seq Scan` | 9.009 | 1.0× | 4 674 | 1.0× | Отброшено `98 133 × 3` строк |
| **Q1a** | `idx_booking_period_gist` (`24 MB`) | `Bitmap Index/Heap Scan` | **0.739** | **12.2×** | **145** | **32.2×** | `Heap Blocks: exact=87` |
| **Q1b** (неделя, `lower`) | ДО (`schema.sql`) | `Parallel Seq Scan` | 8.034 | 1.0× | 4 679 | 1.0× | Неверная оценка `rows=1500` |
| **Q1b** | `idx_booking_starts_brin` (`24 kB`) | `Bitmap Index/Heap Scan` | **0.894** | **9.0×** | **142** | **33.0×** | `lossy=128`, в 84× меньше B-tree |
| **Q1b** | `idx_booking_starts_btree` (`2 016 kB`) | `Index Scan` | **0.508** | **15.8×** | **93** | **50.3×** | `correlation = 1` |
| **Q2** (`pending`, июль) | ДО (`excl_booking_no_overlap`) | `Bitmap Index/Heap Scan` | 6.533 | 1.0× | 4 961 | 1.0× | `Removed: 29 752` (99.2%) |
| **Q2** | `idx_booking_status_starts_btree` (`2 704 kB`) | `Index Scan` | 0.216 | 30.2× | 251 | 19.8× | 0 лишних строк |
| **Q2** | `idx_booking_pending_starts_partial` (`88 kB`) | `Index Scan` | **0.187** | **34.9×** | **251** | **19.8×** | В **30.7×** компактнее составного |
| **Q3a** (`RM-015`, июль) | ДО (`idx_booking_space_id`) | `Bitmap Index/Heap Scan` | 2.449 | 1.0× | 3 011 | 1.0× | 3 000 чтений кучи |
| **Q3a** | `idx_booking_space_starts_inc` (`22 MB`) | **`Index Only Scan`** | **0.055** | **44.5×** | **8** | **376.4×** | **`Heap Fetches: 0`** (Visibility Map) |
| **Q3b** (все комнаты, июль) | ДО (`schema.sql`) | `Parallel Seq Scan` | 13.161 | 1.0× | 4 761 | 1.0× | `Sort + GroupAggregate` |
| **Q3b** | `idx_booking_starts_brin` (`24 kB`) | `Bitmap Index/Heap Scan` | 3.760 | 3.5× | 432 | 11.0× | `HashAggregate` (`32 kB`) |
| **Q3b** | `idx_booking_starts_btree` (`2 016 kB`) | `Index Scan` | **3.173** | **4.15×** | **409** | **11.6×** | `HashAggregate` (`32 kB`) |

- **Антипример низкой селективности (`status = 'completed'`, 75% таблицы):** планировщик осознанно игнорирует составной индекс (`Parallel Seq Scan`: `11.046 ms`, `4 616` буферов) — принудительное использование индекса через `enable_seqscan = off` ухудшает план (`12.576 ms`, `4 819` буферов).
- **Декларативное партиционирование `booking_part` по месяцам (`PARTITION BY RANGE (starts_at)`, 14 партиций — 13 месячных + `DEFAULT`):**
  - **Static (plan-time) pruning (`P1`, июль 2025):** прямой `Seq Scan on booking_part_2025_07` без `Append` (1 из 14 партиций) → **`3.428 ms`**, **`431` буфер** (**3.8× быстрее** и **11.0× меньше буферов**, чем бейслайн `Q3b`); с локальным индексом по `RM-015` (`P1b`) → **`0.346 ms`**, `253` буфера (**7.1× быстрее** бейслайна `Q3a`).
  - **Run-time pruning (`P2`, `PREPARE` + `force_generic_plan`):** отсечение в рантайме с **`Subplans Removed: 13`** (`3.751 ms`, `504` буфера, `Planning Time: 0.009 ms`).
  - **Антипаттерн `date_trunc('month', starts_at)` (`P3`):** ломает pruning — сканируются **все 14 партиций** (`14.839 ms`, `5 253` буфера — в **4.3× медленнее** и в **12.2× дороже по буферам**, чем `P1`).

### Воспроизведение (Практика 6)

```bash
docker compose exec -T db psql -U app -d coworking -v ON_ERROR_STOP=1 < schema.sql
docker compose exec -T db psql -U app -d coworking -v ON_ERROR_STOP=1 < queries/06_generate_data.sql
docker compose exec -T db psql -U app -d coworking -v ON_ERROR_STOP=1 < queries/06_queries_and_indexes.sql
docker compose exec -T db psql -U app -d coworking -v ON_ERROR_STOP=1 < queries/06_partitioning.sql
```

---

## Академическая честность

При структурировании проектной документации, разработке DDL-скриптов и подготовке автотестов ограничений использовался ИИ-ассистент. Все архитектурные решения, тексты SQL-скриптов, ER-диаграммы и результаты тестирования проверены и воспроизведены локально на реальном экземпляре PostgreSQL 16.14 (Docker); каждый элемент схемы, ограничения и сравнительного анализа проработан и готов к пояснению на защите.
