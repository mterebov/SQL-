# Индексы, EXPLAIN ANALYZE и партиционирование — «Coworking Hub»

Отчёт по **Практике 6** выполнен на реальной базе данных проекта **«Coworking Hub»** (`PostgreSQL 16.14`, контейнер `course_db`, БД `coworking`, пользователь `app`, схема [schema.sql](../schema.sql)).

Воспроизводимые SQL-скрипты:
- [queries/06_generate_data.sql](../queries/06_generate_data.sql) — генерация 300 000 бронирований (`generate_series`) с соблюдением всех ограничений целостности;
- [queries/06_queries_and_indexes.sql](../queries/06_queries_and_indexes.sql) — бейслайн «ДО», создание и сравнение 6 вариантов индексов, контрольный антипример низкой селективности и сводка размеров;
- [queries/06_partitioning.sql](../queries/06_partitioning.sql) — декларативное партиционирование `booking_part` по месяцам и проверка plan-time pruning, run-time pruning (`Subplans Removed`) и антипаттерна `date_trunc`.

### Параметры тестового стенда

Зафиксированы запросом к `pg_settings` в контейнере `course_db` (`PostgreSQL 16.14 on aarch64-unknown-linux-gnu`):

| Параметр PostgreSQL | Значение | Комментарий |
| --- | --- | --- |
| `shared_buffers` | `128 MB` (`16384 × 8kB`) | Буферный кэш СУБД |
| `effective_cache_size` | `4 GB` (`524288 × 8kB`) | Оценка кэша ОС + СУБД для планировщика |
| `work_mem` | `4 MB` (`4096 kB`) | Память на сортировку/хэш-агрегацию |
| `seq_page_cost` / `random_page_cost` | `1` / `4` | Базовые стоимости последовательного и случайного чтения |
| `max_parallel_workers_per_gather` | `2` | Разрешены параллельные сканирования (`Parallel Seq Scan`) |
| `enable_partition_pruning` | `on` | Включено отсечение партиций |
| `TimeZone` | `Etc/UTC` | Единый часовой пояс для детерминированности `date_trunc` |

**Методика замеров:** каждый запрос в `EXPLAIN (ANALYZE, BUFFERS)` выполнялся по **2 раза** (прогон 1 — прогрев буферного кэша, прогон 2 — контрольный замер на прогретом кэше с `shared read = 0`), что исключает случайную дисперсию дискового кэша ОС и позволяет воспроизводимо сравнивать алгоритмическую стоимость планов по `Execution Time` и `Buffers (shared hit)`.

---

## Часть 1. Генерация тестового набора данных (300 000 строк)

### 1.1 Устройство генератора (`queries/06_generate_data.sql`)

Для получения реалистичной нагрузки без нарушения ограничений целостности из [schema.sql](../schema.sql) (включая `excl_booking_no_overlap`, `chk_booking_period_valid`, `uq_booking_code`, `chk_booking_code` и внешние ключи `fk_booking_space`, `fk_booking_user`, `fk_booking_checked_in_by`) используется детерминированная генерация через `generate_series`:

1. **Пользователи (`app_user`):** `5 000` учётных записей `user_0001@coworking.ru` .. `user_5000@coworking.ru` (`100` сотрудников `staff` для заполнения `checked_in_by` и `4 900` резидентов `member`).
2. **Иерархия пространств (`space`):** 1 филиал `BR-HUB-01` → 4 зоны `ZN-HUB-01..04` → `100` активных бронируемых комнат `RM-001..RM-100` (`capacity` от `1` до `20`, `hourly_rate` от `400.00` до `5000.00`, типы `desk`, `meeting_room`, `conference_hall`).
3. **Бронирования (`booking`):** декартово произведение `100 комнат × 3 000 слотов = 300 000 строк`.
   - Слот `s ∈ [0, 2999]` начинается в `'2025-01-01 00:00+00' + s * interval '3 hours'` и длится `2 hours` (полуоткрытый интервал `[start, end)`). Между соседними слотами одной комнаты всегда остаётся 1 час буфера, поэтому пересечение в рамках одного `space_id` математически невозможно — все `300 000` строк проходят проверку `excl_booking_no_overlap` за **3.21 с**.
   - **Ключевой приём укладки:** `ORDER BY slot_idx, room_idx` при `INSERT INTO booking` записывает кортежи в страницы кучи строго хронологически. Это даёт идеальную физическую корреляцию времени начала со смещением страницы (`time_page_correlation = 1.0000`, `pg_stats.correlation = 1`), что критично для корректной оценки **BRIN-индекса** (и соответствует реальному append-only профилю новых броней по времени).
   - **Распределение статусов:** биекция `(room_idx * 31 + slot_idx * 17) % 100` (так как `gcd(31, 100) = gcd(17, 100) = 1`) гарантирует равномерное распределение статусов как по месяцам, так и внутри каждой комнаты.
4. **Обновление статистики и Visibility Map:** по завершении транзакции выполняется `VACUUM ANALYZE app_user; VACUUM ANALYZE space; VACUUM ANALYZE booking;`. Это одновременно:
   - актуализирует гистограммы и MCV (`pg_stats`) для корректной оценки кардинальности планировщиком;
   - выставляет биты `all-visible` в карте видимости (**Visibility Map**), без чего невозможен полноценный `Index Only Scan` с `Heap Fetches: 0`.

### 1.2 Фактические характеристики сгенерированного датасета

Фактический вывод контрольных запросов из [queries/06_generate_data.sql](../queries/06_generate_data.sql):

| Метрика | Фактическое значение |
| --- | --- |
| Время генерации + `VACUUM ANALYZE` | **3.21 с** |
| Всего строк в `booking` | **300 000** (`5 000` пользователей, `100` комнат) |
| Диапазон дат (`min(lower)` .. `max(upper)`) | `2025-01-01 00:00:00+00` .. `2026-01-10 23:00:00+00` (13 месяцев) |
| Размер кучи (`pg_relation_size('booking')`) | **36 MB** (`37 814 272` байт, **4 616 страниц** по 8 КБ) |
| Размер исходных индексов (`schema.sql`) | **25 MB** (`25 976 832` байт) |
| Суммарный размер таблицы ДО ПР 6 | **61 MB** (`63 840 256` байт) |
| Физическая корреляция `lower(booking_period)` ↔ `ctid` (страница) | **1.0000** (`pg_stats.correlation = 1` на функциональном индексе) |

**Распределение по статусам:**

| `status` | Кол-во строк | Доля (%) | Роль в экспериментах |
| --- | ---: | ---: | --- |
| `completed` | 225 000 | 75.00% | Низкая селективность — демонстрация, когда B-tree **невыгоден** |
| `cancelled` | 30 000 | 10.00% | Неактивный статус (не входит в `excl_booking_no_overlap`) |
| `confirmed` | 18 000 | 6.00% | Активный статус (входит в `excl_booking_no_overlap`) |
| `expired` | 15 000 | 5.00% | Неактивный статус |
| `checked_in` | 9 000 | 3.00% | Активный статус (входит в `excl_booking_no_overlap`) |
| `pending` | 3 000 | **1.00%** | Высокоселективный статус — идеален для **Partial Index** (`Q2`) |

**Распределение по месяцам:** по `24 800` строк в 31-дневных месяцах 2025 года (`01, 03, 05, 07, 08, 10, 12`), по `24 000` в 30-дневных (`04, 06, 09, 11`), `22 400` в феврале (`2025-02`) и `8 000` в январе `2026-01` (итого ровно `300 000` строк).

### 1.3 Исходные индексы из `schema.sql` (бейслайн «ДО»)

Перед началом экспериментов на таблице `booking` уже существуют 6 индексов из [schema.sql](../schema.sql) (важно зафиксировать их явно, так как `idx_booking_space_id` и `excl_booking_no_overlap` напрямую влияют на исходные планы `Q3a` и `Q2`):

| Индекс | Метод | Размер | Определение |
| --- | --- | ---: | --- |
| `uq_booking_code` | `btree` | 9 264 kB | `UNIQUE (booking_code)` |
| `pk_booking` | `btree` | 6 600 kB | `UNIQUE (booking_id)` |
| `excl_booking_no_overlap` | `gist` | 2 720 kB | `USING gist (space_id, booking_period) WHERE status IN ('pending','confirmed','checked_in')` |
| `idx_booking_space_id` | `btree` | 2 416 kB | `(space_id)` |
| `idx_booking_user_id` | `btree` | 2 336 kB | `(user_id)` |
| `idx_booking_checked_in_by` | `btree` | 2 032 kB | `(checked_in_by)` |

---

## Часть 2. Медленные запросы (бейслайн «ДО»)

Выбраны 3 класса реальных рабочих запросов «Coworking Hub» (5 конкретных SQL-вариантов для чистого сравнения разных типов индексов):
1. **Поиск по периоду (`Q1a`, `Q1b`)** — выборка всех броней за неделю `2025-07-14 .. 2025-07-21` (`5 600` строк ≈ `1.87%` таблицы): через нативный оператор пересечения `&&` (`Q1a`) и через диапазон по дате начала `lower(booking_period)` (`Q1b`).
2. **Операционная очередь по статусу и периоду (`Q2`)** — поиск неподтверждённых заявок `status = 'pending'` за июль 2025 (`248` строк ≈ `0.083%` таблицы).
3. **Аналитические агрегаты по помещениям за месяц (`Q3a`, `Q3b`)** — загрузка одной комнаты `RM-015` за июль 2025 (`Q3a`, `248` строк из `3 000` для этой комнаты) и сводная загрузка всех 100 помещений за июль 2025 (`Q3b`, `24 800` строк ≈ `8.27%` таблицы).

### 2.1 Запрос `Q1a` (пересечение диапазонов `&&`, неделя)

```sql
SELECT booking_id, booking_code, space_id, booking_period, status
FROM booking
WHERE booking_period && tstzrange('2025-07-14 00:00+00', '2025-07-21 00:00+00', '[)');
```

Фактический план «ДО»:

```text
 Gather  (cost=1000.00..7731.50 rows=5530 width=62) (actual time=4.032..8.891 rows=5600 loops=1)
   Workers Planned: 2
   Workers Launched: 2
   Buffers: shared hit=4674
   ->  Parallel Seq Scan on booking  (cost=0.00..6178.50 rows=2304 width=62) (actual time=3.199..6.735 rows=1867 loops=3)
         Filter: (booking_period && '["2025-07-14 00:00:00+00","2025-07-21 00:00:00+00")'::tstzrange)
         Rows Removed by Filter: 98133
         Buffers: shared hit=4674
 Planning Time: 0.181 ms
 Execution Time: 9.009 ms
```

**Диагноз:** полный скан всей таблицы (`Parallel Seq Scan`, `4 674` буфера, отброшено `98 133 × 3 = 294 400` строк = `98.1%`). Существующий индекс `excl_booking_no_overlap` **не может быть использован**, так как он частичный (`WHERE status IN ('pending', 'confirmed', 'checked_in')`), а запрос выбирает брони всех статусов.

### 2.2 Запрос `Q1b` (диапазон по дате начала `lower(booking_period)`, неделя)

```sql
SELECT booking_id, booking_code, space_id, booking_period, status
FROM booking
WHERE lower(booking_period) >= '2025-07-14 00:00+00'
  AND lower(booking_period) <  '2025-07-21 00:00+00';
```

Фактический план «ДО»:

```text
 Gather  (cost=1000.00..8266.00 rows=1500 width=62) (actual time=3.425..7.917 rows=5600 loops=1)
   Workers Planned: 2
   Workers Launched: 2
   Buffers: shared hit=4679
   ->  Parallel Seq Scan on booking  (cost=0.00..7116.00 rows=625 width=62) (actual time=2.639..5.880 rows=1867 loops=3)
         Filter: ((lower(booking_period) >= '2025-07-14 00:00:00+00'::timestamp with time zone) AND (lower(booking_period) < '2025-07-21 00:00:00+00'::timestamp with time zone))
         Rows Removed by Filter: 98133
         Buffers: shared hit=4679
 Planning Time: 0.171 ms
 Execution Time: 8.034 ms
```

**Диагноз:** `Parallel Seq Scan` по всем `4 679` страницам таблицы; кроме того, планировщик сильно ошибается в оценке кардинальности (`rows=1500` при фактических `5600`), поскольку без функционального индекса у PostgreSQL нет статистики для выражения `lower(booking_period)` (используется эвристика `0.5%`).

### 2.3 Запрос `Q2` (редкий статус `pending` + месяц июль 2025)

```sql
SELECT booking_id, booking_code, space_id, user_id, booking_period
FROM booking
WHERE status = 'pending'
  AND lower(booking_period) >= '2025-07-01 00:00+00'
  AND lower(booking_period) <  '2025-08-01 00:00+00';
```

Фактический план «ДО»:

```text
 Bitmap Heap Scan on booking  (cost=1511.78..6809.53 rows=15 width=61) (actual time=3.898..6.357 rows=248 loops=1)
   Recheck Cond: (status = ANY ('{pending,confirmed,checked_in}'::text[]))
   Filter: ((status = 'pending'::text) AND (lower(booking_period) >= '2025-07-01 00:00:00+00'::timestamp with time zone) AND (lower(booking_period) < '2025-08-01 00:00:00+00'::timestamp with time zone))
   Rows Removed by Filter: 29752
   Heap Blocks: exact=4616
   Buffers: shared hit=4961
   ->  Bitmap Index Scan on excl_booking_no_overlap  (cost=0.00..1511.78 rows=30300 width=0) (actual time=1.294..1.294 rows=30000 loops=1)
         Buffers: shared hit=340
 Planning Time: 0.204 ms
 Execution Time: 6.533 ms
```

**Диагноз (нетривиальное наблюдение):** планировщик обнаружил, что предикат `status = 'pending'` подразумевает условие частичного GiST-индекса `excl_booking_no_overlap`, но не может сузить поиск ни по конкретному статусу `pending`, ни по `lower(booking_period)`. В результате индекс выгружает **все 30 000 активных броней** (`340` индексных страниц), которые равномерно разбросаны по **всем 4 616 страницам кучи** (`Heap Blocks: exact=4616`), а фильтр отбрасывает `29 752` строки (`99.2%`)! Суммарно читается `4 961` буфер — даже больше, чем вся таблица.

### 2.4 Запрос `Q3a` (агрегат по помещению `RM-015` за июль 2025)

```sql
SELECT space_id,
       count(*) AS bookings_cnt,
       sum(guests_count) AS total_guests
FROM booking
WHERE space_id = (SELECT space_id FROM space WHERE code = 'RM-015')
  AND lower(booking_period) >= '2025-07-01 00:00+00'
  AND lower(booking_period) <  '2025-08-01 00:00+00'
GROUP BY space_id;
```

Фактический план «ДО»:

```text
 GroupAggregate  (cost=42.11..4409.88 rows=1 width=24) (actual time=2.420..2.421 rows=1 loops=1)
   Buffers: shared hit=3011
   InitPlan 1 (returns $0)
     ->  Seq Scan on space  (cost=0.00..3.31 rows=1 width=8) (actual time=0.003..0.007 rows=1 loops=1)
           Filter: (code = 'RM-015'::text)
           Rows Removed by Filter: 104
           Buffers: shared hit=2
   ->  Bitmap Heap Scan on booking  (cost=38.80..4406.48 rows=15 width=12) (actual time=1.368..2.411 rows=248 loops=1)
         Recheck Cond: (space_id = $0)
         Filter: ((lower(booking_period) >= '2025-07-01 00:00:00+00'::timestamp with time zone) AND (lower(booking_period) < '2025-08-01 00:00:00+00'::timestamp with time zone))
         Rows Removed by Filter: 2752
         Heap Blocks: exact=3000
         Buffers: shared hit=3011
         ->  Bitmap Index Scan on idx_booking_space_id  (cost=0.00..38.80 rows=3000 width=0) (actual time=0.204..0.205 rows=3000 loops=1)
               Index Cond: (space_id = $0)
               Buffers: shared hit=6
 Planning Time: 0.221 ms
 Execution Time: 2.449 ms
```

**Диагноз:** существующий индекс `idx_booking_space_id` находит все `3 000` брони комнаты `RM-015` за весь год. Так как таблица уложена хронологически (100 комнат в каждом временном слоте), каждая бронь `RM-015` лежит на отдельной странице кучи — `Bitmap Heap Scan` вынужден поднять **3 000 страниц кучи** (`shared hit=3011`), после чего `2 752` строки (`91.7%`) выбрасываются фильтром по июлю.

### 2.5 Запрос `Q3b` (сводный агрегат по всем помещениям за июль 2025)

```sql
SELECT space_id,
       count(*) AS bookings_cnt,
       sum(guests_count) AS total_guests
FROM booking
WHERE lower(booking_period) >= '2025-07-01 00:00+00'
  AND lower(booking_period) <  '2025-08-01 00:00+00'
GROUP BY space_id
ORDER BY bookings_cnt DESC;
```

Фактический план «ДО»:

```text
 Sort  (cost=8181.20..8181.45 rows=100 width=24) (actual time=12.465..13.053 rows=100 loops=1)
   Sort Key: (count(*)) DESC
   Sort Method: quicksort  Memory: 29kB
   Buffers: shared hit=4761
   ->  Finalize GroupAggregate  (cost=8145.05..8177.88 rows=100 width=24) (actual time=11.891..13.025 rows=100 loops=1)
         Group Key: space_id
         Buffers: shared hit=4761
         ->  Gather Merge  (cost=8145.05..8175.38 rows=200 width=24) (actual time=11.879..13.001 rows=300 loops=1)
               Workers Planned: 2
               Workers Launched: 2
               Buffers: shared hit=4761
               ->  Partial GroupAggregate  (cost=7145.02..7152.27 rows=100 width=24) (actual time=9.282..9.791 rows=100 loops=3)
                     Group Key: space_id
                     Buffers: shared hit=4761
                     ->  Sort  (cost=7145.02..7146.59 rows=625 width=12) (actual time=9.264..9.457 rows=8267 loops=3)
                           Sort Key: space_id
                           Sort Method: quicksort  Memory: 708kB
                           Buffers: shared hit=4761
                           ->  Parallel Seq Scan on booking  (cost=0.00..7116.00 rows=625 width=12) (actual time=3.934..8.518 rows=8267 loops=3)
                                 Filter: ((lower(booking_period) >= '2025-07-01 00:00:00+00'::timestamp with time zone) AND (lower(booking_period) < '2025-08-01 00:00:00+00'::timestamp with time zone))
                                 Rows Removed by Filter: 91733
                                 Buffers: shared hit=4685
 Planning Time: 0.218 ms
 Execution Time: 13.161 ms
```

**Диагноз:** полный `Parallel Seq Scan` (`4 761` буфер, отброшено `91 733 × 3 = 275 200` строк = `91.7%`), плюс параллельная сортировка для `GroupAggregate` из-за заниженной оценки строк (`rows=625` на воркера вместо фактических `8 267`).

---

## Часть 3. Сравнение 6 вариантов индексов («ДО / ПОСЛЕ»)

Все 6 индексов были сначала замерены **изолированно** (по одному индексу за раз, с `VACUUM ANALYZE booking`), чтобы исключить взаимное перекрытие, а затем — **совместно**, чтобы проверить финальный выбор стоимостного оптимизатора PostgreSQL 16.

### 3.1 Паспорт всех 6 экспериментальных индексов (размер и время построения)

| № | Индекс | Тип / метод | Время построения | Размер на диске | Байты | Целевые запросы и назначение |
| :-: | --- | --- | ---: | ---: | ---: | --- |
| 1 | `idx_booking_period_gist` | `GiST` | 1.602 с | **24 MB** | 24 813 568 | `Q1a` — нативные диапазонные операторы (`&&`, `@>`, `<@`) |
| 2 | `idx_booking_starts_brin` | `BRIN` (`pages_per_range=32`) | **0.062 с** | **24 kB** (3 стр.) | 24 576 | `Q1b`, `Q3b` — сверхкомпактный индекс для хронологической кучи (`corr=1.0`) |
| 3 | `idx_booking_starts_btree` | Функциональный `B-tree` | 0.069 с | **2 016 kB** | 2 064 384 | `Q1b`, `Q2`, `Q3b` — точный диапазонный поиск по `lower(booking_period)` |
| 4 | `idx_booking_status_starts_btree` | Составной `B-tree` | 0.125 с | **2 704 kB** | 2 768 896 | `Q2` — предикат равенства `status` + диапазон `lower(booking_period)` |
| 5 | `idx_booking_pending_starts_partial` | Частичный `B-tree` (`WHERE status='pending'`) | **0.050 с** | **88 kB** | 90 112 | `Q2` — только ~1% строк (`3 000` из `300 000`), в **30.7×** меньше составного |
| 6 | `idx_booking_space_starts_inc` | Покрывающий `B-tree` с `INCLUDE` | 0.140 с | **22 MB** | 23 101 440 | `Q3a` — `Index Only Scan` с `Heap Fetches: 0` |

> **Сравнение компактности:** `idx_booking_starts_brin` (`24 kB`) в **84 раза** меньше функционального B-tree (`2 016 kB`) и в **1 010 раз** меньше GiST (`24 MB`), а `idx_booking_pending_starts_partial` (`88 kB`) в **30.7 раза** меньше составного B-tree (`2 704 kB`).

### 3.2 Реальные планы «ПОСЛЕ» и разбор механизмов планировщика

#### 1) `GiST` (`idx_booking_period_gist`) на `Q1a`

```sql
CREATE INDEX idx_booking_period_gist ON booking USING gist (booking_period);
```

```text
 Bitmap Heap Scan on booking  (cost=276.24..5205.19 rows=5672 width=62) (actual time=0.212..0.603 rows=5600 loops=1)
   Recheck Cond: (booking_period && '["2025-07-14 00:00:00+00","2025-07-21 00:00:00+00")'::tstzrange)
   Heap Blocks: exact=87
   Buffers: shared hit=145
   ->  Bitmap Index Scan on idx_booking_period_gist  (cost=0.00..274.82 rows=5672 width=0) (actual time=0.197..0.197 rows=5600 loops=1)
         Index Cond: (booking_period && '["2025-07-14 00:00:00+00","2025-07-21 00:00:00+00")'::tstzrange)
         Buffers: shared hit=58
 Planning Time: 0.187 ms
 Execution Time: 0.739 ms
```

**Почему изменился план:** обычный B-tree не поддерживает оператор пересечения интервалов `&&`, тогда как R-дерево внутри GiST индексирует ограничивающие интервалы. Вместо `4 674` страниц сканируется лишь `58` страниц GiST + `87` смежных страниц кучи = **`145` буферов** (**−96.9%**), время упало с `9.009 мс` до **`0.739 мс`** (**12.2×**). Плата за универсальность — самый большой размер (`24 MB`) и время построения (`1.602 с`).

#### 2) `BRIN` (`idx_booking_starts_brin`, `24 kB`) на `Q1b` и `Q3b`

```sql
CREATE INDEX idx_booking_starts_brin
    ON booking USING brin (lower(booking_period)) WITH (pages_per_range = 32);
```

План для `Q1b` (1 неделя):

```text
 Bitmap Heap Scan on booking  (cost=13.36..4999.30 rows=5329 width=62) (actual time=0.093..0.760 rows=5600 loops=1)
   Recheck Cond: ((lower(booking_period) >= '2025-07-14 00:00:00+00'::timestamp with time zone) AND (lower(booking_period) < '2025-07-21 00:00:00+00'::timestamp with time zone))
   Rows Removed by Index Recheck: 2720
   Heap Blocks: lossy=128
   Buffers: shared hit=142
   ->  Bitmap Index Scan on idx_booking_starts_brin  (cost=0.00..12.02 rows=6207 width=0) (actual time=0.018..0.018 rows=1280 loops=1)
         Index Cond: ((lower(booking_period) >= '2025-07-14 00:00:00+00'::timestamp with time zone) AND (lower(booking_period) < '2025-07-21 00:00:00+00'::timestamp with time zone))
         Buffers: shared hit=9
 Planning Time: 0.188 ms
 Execution Time: 0.894 ms
```

План для `Q3b` (июль по всем помещениям):

```text
 Sort  (cost=5318.08..5318.33 rows=100 width=24) (actual time=3.725..3.727 rows=100 loops=1)
   Sort Key: (count(*)) DESC
   Sort Method: quicksort  Memory: 29kB
   Buffers: shared hit=432
   ->  HashAggregate  (cost=5313.76..5314.76 rows=100 width=24) (actual time=3.700..3.706 rows=100 loops=1)
         Group Key: space_id
         Batches: 1  Memory Usage: 32kB
         Buffers: shared hit=429
         ->  Bitmap Heap Scan on booking  (cost=18.20..5130.76 rows=24400 width=12) (actual time=0.115..2.059 rows=24800 loops=1)
               Recheck Cond: ((lower(booking_period) >= '2025-07-01 00:00:00+00'::timestamp with time zone) AND (lower(booking_period) < '2025-08-01 00:00:00+00'::timestamp with time zone))
               Rows Removed by Index Recheck: 2240
               Heap Blocks: lossy=416
               Buffers: shared hit=429
               ->  Bitmap Index Scan on idx_booking_starts_brin  (cost=0.00..12.10 rows=24828 width=0) (actual time=0.023..0.024 rows=4160 loops=1)
                     Index Cond: ((lower(booking_period) >= '2025-07-01 00:00:00+00'::timestamp with time zone) AND (lower(booking_period) < '2025-08-01 00:00:00+00'::timestamp with time zone))
                     Buffers: shared hit=8
 Planning Time: 0.309 ms
 Execution Time: 3.760 ms
```

**Почему BRIN сработал настолько хорошо:** BRIN хранит только пары `(min, max)` для каждого диапазона из 32 страниц (всего `⌈4616 / 32⌉ = 145` записей — индекс занимает **3 страницы = 24 КБ**!). Благодаря `time_page_correlation = 1.0000` для недельного запроса `Q1b` подходят только `4` блока по 32 страницы (`Heap Blocks: lossy=128`, отброшено при `Recheck` лишь `2 720` пограничных строк), а для месячного `Q3b` — `13` блоков (`lossy=416`). Буферы упали в **33×** (`Q1b`) и **11×** (`Q3b`).
*Важное ограничение:* если в таблице начнётся активный поток `UPDATE` с перемещением старых строк в конец кучи (падение `correlation` к `0`), диапазоны `(min, max)` начнут перекрываться, и эффективность BRIN деградирует до `Seq Scan`.

#### 3) Функциональный `B-tree` (`idx_booking_starts_btree`, `2 016 kB`) на `Q1b`, `Q2`, `Q3b`

```sql
CREATE INDEX idx_booking_starts_btree ON booking (lower(booking_period));
```

После `ANALYZE booking` планировщик собрал статистику по выражению в `pg_stats` (`tablename = 'idx_booking_starts_btree'`, `attname = 'lower'`, **`correlation = 1`**).

- `Q1b`: `Index Scan using idx_booking_starts_btree` → **`0.508 ms`**, **`93` буфера** (было `8.034 ms` / `4 679` буферов — **15.8× быстрее**, **50.3× меньше буферов**!). Точное позиционирование на первую и последнюю строку недели без `lossy`-блоков и `Recheck`, поэтому `B-tree` быстрее `BRIN` (`0.508` vs `0.894 ms`, `93` vs `142` буфера).
- `Q3b`: `Index Scan` + `HashAggregate` → **`3.173 ms`**, **`409` буферов** (было `13.161 ms` / `4 761` буфер — **4.15× быстрее**, **11.6× меньше буферов**!). Заметьте, что благодаря точной оценке строк (`rows=24969` при факте `24800`) планировщик также заменил дорогую сортировку `Sort + GroupAggregate` на однопроходный `HashAggregate` (`32 kB` RAM).
- `Q2`: `Index Scan` по дате → `1.301 ms`, `406` буферов, но всё ещё отбрасывает `Rows Removed by Filter: 24552` (99% строк июля не имеют статус `pending`).

#### 4) Составной `B-tree` (`idx_booking_status_starts_btree`, `2 704 kB`) vs 5) Частичный `B-tree` (`idx_booking_pending_starts_partial`, `88 kB`) на `Q2`

```sql
-- Составной (индексирует все 300 000 строк; порядок: равенство status -> диапазон даты)
CREATE INDEX idx_booking_status_starts_btree
    ON booking (status, lower(booking_period));

-- Частичный (индексирует только 3 000 строк со status = 'pending')
CREATE INDEX idx_booking_pending_starts_partial
    ON booking (lower(booking_period))
    WHERE status = 'pending';
```

Фактический план `Q2` с составным `idx_booking_status_starts_btree`:

```text
 Index Scan using idx_booking_status_starts_btree on booking  (cost=0.42..770.15 rows=240 width=61) (actual time=0.016..0.193 rows=248 loops=1)
   Index Cond: ((status = 'pending'::text) AND (lower(booking_period) >= '2025-07-01 00:00:00+00'::timestamp with time zone) AND (lower(booking_period) < '2025-08-01 00:00:00+00'::timestamp with time zone))
   Buffers: shared hit=251
 Planning Time: 0.260 ms
 Execution Time: 0.216 ms
```

Фактический план `Q2` с частичным `idx_booking_pending_starts_partial`:

```text
 Index Scan using idx_booking_pending_starts_partial on booking  (cost=0.28..8.54 rows=13 width=61) (actual time=0.007..0.173 rows=248 loops=1)
   Index Cond: ((lower(booking_period) >= '2025-07-01 00:00:00+00'::timestamp with time zone) AND (lower(booking_period) < '2025-08-01 00:00:00+00'::timestamp with time zone))
   Buffers: shared hit=251
 Planning Time: 0.250 ms
 Execution Time: 0.187 ms
```

**Разбор сравнения:**
- Оба индекса полностью убирают `Rows Removed by Filter` (0 лишних строк вместо `29 752`!), читают ровно `3` индексные страницы + `248` страниц кучи (`251` буфер) и ускоряют `Q2` в **30.2× – 34.9×** (`6.533 ms` → **`0.187 ms`**).
- При этом частичный индекс занимает **88 kB против 2 704 kB** (**в 30.7 раза меньше**), строится в 2.5 раза быстрее (`0.050 с` vs `0.125 с`), **не обновляется** при записи/изменении 99% остальных броней (`completed`, `cancelled`, `confirmed`, `checked_in`, `expired`), а при одновременном наличии обоих индексов оптимизатор неизменно выбирает именно `idx_booking_pending_starts_partial` (`cost=0.28..15.86` против `0.42..770.15`).
- Обратный порядок колонок `(lower(booking_period), status)` в составном индексе был бы хуже: после диапазонного условия по дате индекс не смог бы сузить диапазон B-tree по `status` и просканировал бы все `24 800` индексных записей июля вместо `248`.

#### 6) Покрывающий `B-tree` с `INCLUDE` (`idx_booking_space_starts_inc`, `22 MB`) на `Q3a`

```sql
CREATE INDEX idx_booking_space_starts_inc
    ON booking (space_id, lower(booking_period))
    INCLUDE (guests_count, status, booking_period);
VACUUM ANALYZE booking;
```

Фактический план `Q3a`:

```text
 GroupAggregate  (cost=3.73..22.56 rows=1 width=24) (actual time=0.038..0.038 rows=1 loops=1)
   Buffers: shared hit=8
   InitPlan 1 (returns $0)
     ->  Seq Scan on space  (cost=0.00..3.31 rows=1 width=8) (actual time=0.003..0.006 rows=1 loops=1)
           Filter: (code = 'RM-015'::text)
           Rows Removed by Filter: 104
           Buffers: shared hit=2
   ->  Index Only Scan using idx_booking_space_starts_inc on booking  (cost=0.42..18.00 rows=248 width=12) (actual time=0.019..0.029 rows=248 loops=1)
         Index Cond: ((space_id = $0) AND ((lower(booking_period)) >= '2025-07-01 00:00:00+00'::timestamp with time zone) AND ((lower(booking_period)) < '2025-08-01 00:00:00+00'::timestamp with time zone))
         Heap Fetches: 0
         Buffers: shared hit=8
 Planning Time: 0.258 ms
 Execution Time: 0.055 ms
```

**Два критических внутренних механизма PostgreSQL 16, подтверждённых в эксперименте:**
1. **Visibility Map и `Heap Fetches: 0`:** индекс в PostgreSQL не хранит MVCC-метаданные (`xmin`/`xmax`). Чтобы не ходить в кучу для проверки видимости каждой из 248 строк, исполнитель сверяется с картой видимости (`Visibility Map`). После `VACUUM ANALYZE` все страницы помечены `all-visible` → **`Heap Fetches: 0`**, число буферов рухнуло с `3 011` до **`8`** (`2` на `space` + `6` на листья индекса — **в 376.4 раза меньше!**), а время — с `2.449 ms` до **`0.055 ms`** (**в 44.5 раза быстрее!**).
2. **Нюанс `check_index_only()` для функционального ключа:** в ходе тестирования было обнаружено, что при определении `INCLUDE (guests_count, status)` (без исходного столбца `booking_period`) PostgreSQL 16 **не разрешает `Index Only Scan`** для выражения `lower(booking_period)` в `WHERE` и откатывается к `Bitmap Heap Scan` (`255` буферов, `0.318 ms`, 248 чтений кучи). Добавление исходного столбца `booking_period` в `INCLUDE` удовлетворяет проверке `check_index_only()` и моментально включает `Index Only Scan` (`8` буферов, `0.055 ms`). *(Альтернатива без увеличения размера индекса — материализованный столбец `starts_at TIMESTAMPTZ GENERATED ALWAYS AS (lower(booking_period)) STORED`, как в `booking_part`.)*

---

### 3.3 Сводная таблица «ДО / ПОСЛЕ» (все запросы и индексы)

| Запрос | Вариант (режим) | Тип сканирования | Exec (ms) | Ускорение | Buffers (`hit`) | Снижение I/O | Детали плана |
| --- | --- | --- | ---: | ---: | ---: | ---: | --- |
| **Q1a** (неделя, `&&`) | ДО (`schema.sql`) | `Parallel Seq Scan` | 9.009 | 1.0× | 4 674 | 1.0× | `Rows Removed: 98 133 × 3` |
| **Q1a** | `idx_booking_period_gist` (24 MB) | `Bitmap Index/Heap Scan` | **0.739** | **12.2×** | **145** | **32.2×** | `Heap Blocks: exact=87` |
| **Q1b** (неделя, `lower`) | ДО (`schema.sql`) | `Parallel Seq Scan` | 8.034 | 1.0× | 4 679 | 1.0× | `Rows Removed: 98 133 × 3` |
| **Q1b** | `idx_booking_starts_brin` (**24 kB**) | `Bitmap Index/Heap Scan` | **0.894** | **9.0×** | **142** | **33.0×** | `lossy=128`, `Recheck: 2 720` |
| **Q1b** | `idx_booking_starts_btree` (2 016 kB) | `Index Scan` | **0.508** | **15.8×** | **93** | **50.3×** | `correlation = 1` |
| **Q2** (`pending`, июль) | ДО (`excl_booking_no_overlap`) | `Bitmap Index/Heap Scan` | 6.533 | 1.0× | 4 961 | 1.0× | `Heap Blocks: 4 616`, `Removed: 29 752` |
| **Q2** | `idx_booking_starts_brin` (24 kB) | `Bitmap Index/Heap Scan` | 2.374 | 2.8× | 429 | 11.6× | `Filter Removed: 24 552` |
| **Q2** | `idx_booking_starts_btree` (2 016 kB) | `Index Scan` | 1.301 | 5.0× | 406 | 12.2× | `Filter Removed: 24 552` |
| **Q2** | `idx_booking_status_starts_btree` (2 704 kB) | `Index Scan` | 0.216 | 30.2× | 251 | 19.8× | 0 лишних строк |
| **Q2** | `idx_booking_pending_starts_partial` (**88 kB**) | `Index Scan` | **0.187** | **34.9×** | **251** | **19.8×** | В **30.7×** компактнее составного |
| **Q3a** (`RM-015`, июль) | ДО (`idx_booking_space_id`) | `Bitmap Index/Heap Scan` | 2.449 | 1.0× | 3 011 | 1.0× | `Heap Blocks: 3 000`, `Removed: 2 752` |
| **Q3a** | `idx_booking_space_starts_inc` (22 MB) | **`Index Only Scan`** | **0.055** | **44.5×** | **8** | **376.4×** | **`Heap Fetches: 0`** |
| **Q3b** (все комнаты, июль) | ДО (`schema.sql`) | `Parallel Seq Scan` | 13.161 | 1.0× | 4 761 | 1.0× | `Sort + GroupAggregate` |
| **Q3b** | `idx_booking_starts_brin` (**24 kB**) | `Bitmap Index/Heap Scan` | 3.760 | 3.5× | 432 | 11.0× | `lossy=416` + `HashAggregate` |
| **Q3b** | `idx_booking_starts_btree` (2 016 kB) | `Index Scan` | **3.173** | **4.15×** | **409** | **11.6×** | `HashAggregate` (`32 kB`) |

**Совместный режим (все 6 индексов активны одновременно):** оптимизатор выбрал ровно лучший индекс для каждого запроса — `idx_booking_period_gist` (`Q1a`, `0.645 ms`), `idx_booking_starts_btree` (`Q1b`, `0.509 ms` и `Q3b`, `3.169 ms`), `idx_booking_pending_starts_partial` (`Q2`, `0.201 ms`), `idx_booking_space_starts_inc` (`Q3a`, `0.053 ms`, `Heap Fetches: 0`).

---

### 3.4 Когда индекс НЕ выгоден: антипример низкой селективности (`status = 'completed'`, 75%)

При наличии составного индекса `idx_booking_status_starts_btree` был выполнен контрольный запрос по самому частому статусу `completed` (`225 000` из `300 000` строк = **75%** таблицы):

```sql
SELECT count(*) AS completed_cnt, sum(guests_count) AS total_guests
FROM booking
WHERE status = 'completed';
```

**Выбор планировщика по умолчанию (индекс осознанно проигнорирован):**

```text
 Finalize Aggregate  (cost=7650.47..7650.48 rows=1 width=16) (actual time=9.847..11.018 rows=1 loops=1)
   Buffers: shared hit=4616
   ->  Gather  (cost=7650.25..7650.46 rows=2 width=16) (actual time=9.810..11.015 rows=3 loops=1)
         Workers Planned: 2 / Workers Launched: 2
         ->  Partial Aggregate  (cost=6650.25..6650.26 rows=1 width=16) (actual time=9.055..9.055 rows=1 loops=3)
               ->  Parallel Seq Scan on booking  (cost=0.00..6178.50 rows=94350 width=4) (actual time=0.003..6.472 rows=75000 loops=3)
                     Filter: (status = 'completed'::text)
                     Rows Removed by Filter: 25000
                     Buffers: shared hit=4616
 Execution Time: 11.046 ms
```

**Принудительное включение индекса (`SET enable_seqscan = off;`):**

```text
 Finalize Aggregate  (cost=10046.68..10046.69 rows=1 width=16) (actual time=11.245..12.546 rows=1 loops=1)
   Buffers: shared hit=4819
   ->  Gather  (cost=10046.46..10046.67 rows=2 width=16) (actual time=11.178..12.543 rows=3 loops=1)
         ->  Partial Aggregate ...
               ->  Parallel Bitmap Heap Scan on booking  (cost=2779.33..8574.71 rows=94350 width=4) (actual time=1.794..7.209 rows=75000 loops=3)
                     Recheck Cond: (status = 'completed'::text)
                     Buffers: shared hit=4819
                     ->  Bitmap Index Scan on idx_booking_status_starts_btree  (cost=0.00..2722.72 rows=226440 width=0) (actual time=2.151..2.151 rows=225000 loops=1)
                           Index Cond: (status = 'completed'::text)
                           Buffers: shared hit=203
 Execution Time: 12.576 ms
```

**Вывод:** так как 75% строк разбросаны по **каждой** странице кучи (`4 616` страниц), чтение через индекс всё равно вынуждает прочитать всю кучу целиком **плюс** `203` страницы самого индекса и построить битовую карту — план становится дороже по стоимости (`10046.69` против `7650.48`), тратит больше буферов (`4 819` против `4 616`) и выполняется медленнее (`12.576 ms` против `11.046 ms`). Поэтому индексировать низкоселективные флаги/статусы целиком бессмысленно — для редких значений используют **частичные индексы**.

---

## Часть 4. Декларативное партиционирование `booking` по месяцам

### 4.1 Архитектура `booking_part` и ограничения PostgreSQL

В [queries/06_partitioning.sql](../queries/06_partitioning.sql) создана партиционированная таблица `booking_part` (`PARTITION BY RANGE (starts_at)`) с явными столбцами `starts_at TIMESTAMPTZ NOT NULL`, `ends_at TIMESTAMPTZ NOT NULL` и сохранением `booking_period TSTZRANGE` (связь гарантируется `CHECK (ends_at > starts_at AND booking_period = tstzrange(starts_at, ends_at, '[)'))`).

**Два принципиальных архитектурных ограничения PostgreSQL:**
1. **Ключ партиционирования в `PRIMARY KEY` и `UNIQUE`:** объявлены `PRIMARY KEY (booking_id, starts_at)` и `UNIQUE (booking_code, starts_at)`. В PostgreSQL отсутствуют глобальные индексы поверх всех партиций — каждый индекс уникальности проверяется строго локально в пределах одной дочерней таблицы. Без включения `starts_at` СУБД не может гарантировать уникальность `booking_id` или `booking_code` между разными месяцами и запрещает создание такого ограничения на уровне DDL.
2. **Локальность `EXCLUDE USING gist`:** по той же причине ограничение непересечения активных броней нельзя объявить глобально на родителе `booking_part`. На практике его объявляют локально на каждой партиции (защищает все брони внутри месяца), а редкий пограничный случай (бронь, переходящая через полночь 1-го числа) страхуют проверкой в функции бронирования (как `book_space_pessimistic` из ПР 5) или ограничением длительности слота.

Создано **14 партиций**: 13 месячных (`booking_part_2025_01` .. `booking_part_2026_01`) + страховочная `booking_part_default DEFAULT`. Локальный индекс `CREATE INDEX idx_booking_part_space_starts ON booking_part (space_id, starts_at);` автоматически размножился на все **14 дочерних таблиц** (`child_space_starts_indexes = 14`).

**Фактическое распределение данных по партициям (выборочно, всего `300 000` строк):**

| Партиция | Границы (`starts_at`) | Строк | Таблица | Индексы |
| --- | --- | ---: | ---: | ---: |
| `booking_part_2025_01` | `[2025-01-01, 2025-02-01)` | 24 800 | 3 424 kB | 2 560 kB |
| `booking_part_2025_02` | `[2025-02-01, 2025-03-01)` | 22 400 | 3 096 kB | 2 312 kB |
| `booking_part_2025_03` .. `2025_12` | (по месяцам 2025 года) | 24 000–24 800 | 3 312–3 424 kB | 2 472–2 560 kB |
| **`booking_part_2025_07`** | `[2025-07-01, 2025-08-01)` | **24 800** | **3 424 kB** | **2 560 kB** |
| `booking_part_2026_01` | `[2026-01-01, 2026-02-01)` | 8 000 | 1 104 kB | 864 kB |
| `booking_part_default` | `DEFAULT` | **0** | 0 bytes | 24 kB |

---

### 4.2 Проверка Partition Pruning в `EXPLAIN (ANALYZE, BUFFERS)`

#### Сценарий 1. Plan-time (static) pruning — отсечение на этапе планирования

Запрос-эквивалент `Q3b` (все комнаты за июль 2025):

```sql
SELECT space_id, count(*) AS bookings_cnt, sum(guests_count) AS total_guests
FROM booking_part
WHERE starts_at >= '2025-07-01 00:00:00+00'
  AND starts_at <  '2025-08-01 00:00:00+00'
GROUP BY space_id
ORDER BY bookings_cnt DESC;
```

```text
 Sort  (cost=990.30..990.55 rows=100 width=24) (actual time=3.403..3.405 rows=100 loops=1)
   Sort Key: (count(*)) DESC
   Sort Method: quicksort  Memory: 29kB
   Buffers: shared hit=431
   ->  HashAggregate  (cost=985.98..986.98 rows=100 width=24) (actual time=3.385..3.390 rows=100 loops=1)
         Group Key: booking_part.space_id
         Batches: 1  Memory Usage: 32kB
         Buffers: shared hit=428
         ->  Seq Scan on booking_part_2025_07 booking_part  (cost=0.00..800.00 rows=24797 width=12) (actual time=0.002..1.674 rows=24800 loops=1)
               Filter: ((starts_at >= '2025-07-01 00:00:00+00'::timestamp with time zone) AND (starts_at < '2025-08-01 00:00:00+00'::timestamp with time zone))
               Buffers: shared hit=428
 Planning Time: 0.324 ms
 Execution Time: 3.428 ms
```

**Результат:** планировщик отбросил **13 из 14 партиций до старта выполнения** — в плане отсутствует даже узел `Append`, выполняется прямой `Seq Scan on booking_part_2025_07` (`431` буфер вместо `4 761` на непартиционированной `booking` без индекса; **`3.428 ms` против `13.161 ms`** — **3.8× быстрее** и в **11.0× меньше буферов** без единого индекса по `starts_at`!).

**Бонус — static pruning + локальный индекс (`P1b`, комната `RM-015` за июль 2025):**

```text
 GroupAggregate  (cost=10.76..399.54 rows=1 width=24) (actual time=0.326..0.326 rows=1 loops=1)
   Buffers: shared hit=253
   InitPlan 1 (returns $0)
     ->  Seq Scan on space ...
   ->  Bitmap Heap Scan on booking_part_2025_07 booking_part  (cost=7.45..394.98 rows=248 width=12) (actual time=0.038..0.315 rows=248 loops=1)
         Recheck Cond: ((space_id = $0) AND (starts_at >= '2025-07-01 00:00:00+00'::timestamp with time zone) AND (starts_at < '2025-08-01 00:00:00+00'::timestamp with time zone))
         Heap Blocks: exact=248
         Buffers: shared hit=253
         ->  Bitmap Index Scan on booking_part_2025_07_space_id_starts_at_idx  (cost=0.00..7.39 rows=248 width=0) (actual time=0.025..0.025 rows=248 loops=1)
               Index Cond: ((space_id = $0) AND (starts_at >= '2025-07-01 00:00:00+00'::timestamp with time zone) AND (starts_at < '2025-08-01 00:00:00+00'::timestamp with time zone))
               Buffers: shared hit=5
 Execution Time: 0.346 ms
```

Используется только компактный локальный индекс `booking_part_2025_07_space_id_starts_at_idx` (`5` страниц!), **7.1× быстрее** и в **11.9× меньше буферов**, чем бейслайн `Q3a`.

---

#### Сценарий 2. Run-time pruning (`Subplans Removed: 13`)

При использовании подготовленного запроса (`PREPARE`) с `SET plan_cache_mode = force_generic_plan;` границы `$1` и `$2` неизвестны на этапе построения кэшированного плана. Планировщик включает в `Parallel Append` все 14 партиций, а **исполнитель отсекает 13 лишних партиций в рантайме** при подстановке параметров `EXECUTE q_month('2025-07-01+00', '2025-08-01+00')`:

```text
 Sort  (cost=8892.66..8892.91 rows=100 width=24) (actual time=3.660..3.696 rows=100 loops=1)
   Sort Key: (count(*)) DESC
   Sort Method: quicksort  Memory: 29kB
   Buffers: shared hit=504
   ->  Finalize GroupAggregate  (cost=8856.47..8889.34 rows=100 width=24) (actual time=2.725..3.687 rows=100 loops=1)
         Group Key: booking_part.space_id
         ->  Gather Merge  (cost=8856.47..8886.84 rows=200 width=24) (actual time=2.704..3.661 rows=300 loops=1)
               Workers Planned: 2 / Workers Launched: 2
               ->  Partial GroupAggregate ...
                     ->  Sort ...
                           ->  Parallel Append  (cost=0.00..7827.20 rows=629 width=12) (actual time=0.002..0.909 rows=8267 loops=3)
                                 Buffers: shared hit=428
                                 Subplans Removed: 13
                                 ->  Parallel Seq Scan on booking_part_2025_07 booking_part_1  (cost=0.00..646.82 rows=73 width=12) (actual time=0.002..0.611 rows=8267 loops=3)
                                       Filter: ((starts_at >= $1) AND (starts_at < $2))
                                       Buffers: shared hit=428
 Planning Time: 0.009 ms
 Execution Time: 3.751 ms
```

**Результат:** строка **`Subplans Removed: 13`** подтверждает отсечение в рантайме; физически сканируется только `booking_part_2025_07` (`428` страниц данных, `3.751 ms`), а `Planning Time` на кэшированном generic-плане составляет всего **`0.009 ms`**.

---

#### Сценарий 3. Антипаттерн — `date_trunc('month', starts_at)` ломает pruning

```sql
SELECT space_id, count(*) AS bookings_cnt, sum(guests_count) AS total_guests
FROM booking_part
WHERE date_trunc('month', starts_at) = '2025-07-01 00:00+00'::timestamptz
GROUP BY space_id
ORDER BY bookings_cnt DESC;
```

```text
 Sort  (cost=8892.66..8892.91 rows=100 width=24) (actual time=13.897..14.768 rows=100 loops=1)
   Buffers: shared hit=5253
   ->  Finalize GroupAggregate ...
         ->  Gather Merge ...
               ->  Partial GroupAggregate ...
                     ->  Sort ...
                           ->  Parallel Append  (cost=0.00..7827.20 rows=629 width=12) (actual time=8.235..10.310 rows=8267 loops=3)
                                 Buffers: shared hit=5177
                                 ->  Parallel Seq Scan on booking_part_2025_01 ... (Rows Removed by Filter: 24800, Buffers: 428)
                                 ->  Parallel Seq Scan on booking_part_2025_03 ... (Rows Removed by Filter: 24800, Buffers: 428)
                                 ->  Parallel Seq Scan on booking_part_2025_05 ... (Rows Removed by Filter: 24800, Buffers: 428)
                                 ->  Parallel Seq Scan on booking_part_2025_07 ... (actual rows=24800, Buffers: 428)
                                 ... (просканированы ВСЕ 14 партиций, включая booking_part_2026_01 и booking_part_default!)
 Planning Time: 1.048 ms
 Execution Time: 14.839 ms
```

**Почему pruning сломался:** отсечение партиций работает только для «чистых» sargable-предикатов над самим ключом партиционирования (`starts_at >= ... AND starts_at < ...`). Обёртка `date_trunc('month', starts_at)` скрывает границы интервала от механизма partition pruning — PostgreSQL вынужден сканировать **все 14 партиций** (`5 253` буфера, `14.839 ms`), что в **4.3× медленнее** и в **12.2× дороже по буферам**, чем static pruning (`3.428 ms`, `431` буфер), и даже хуже непартиционированной таблицы `booking` (`13.161 ms`, `4 761` буфер) из-за накладных расходов `Append` и вызова `date_trunc` на 300 000 строк.

### 4.3 Сводное сравнение партиционирования (`booking_part` vs `booking`)

| Сценарий (июль 2025, 24 800 строк) | Таблица | Просканировано партиций | Plan (ms) | Exec (ms) | Buffers | Вывод |
| --- | --- | --- | ---: | ---: | ---: | --- |
| Бейс-лайн `Q3b` (без индекса по дате) | `booking` | 1 (вся, 300k строк) | 0.218 | 13.161 | 4 761 | Полный `Parallel Seq Scan` |
| **`P1` Static pruning** (`starts_at >= ... AND < ...`) | `booking_part` | **1 из 14** (`2025_07`) | 0.324 | **3.428** | **431** | **3.8× быстрее**, **11.0×** меньше буферов |
| **`P2` Run-time pruning** (`PREPARE`, generic) | `booking_part` | **1 из 14** (`Subplans Removed: 13`) | **0.009** | **3.751** | **504** | Отсечение на этапе выполнения |
| **`P3` Антипаттерн** (`date_trunc(...)`) | `booking_part` | **14 из 14** (все) | 1.048 | 14.839 | 5 253 | Деградация: в **4.3×** медленнее `P1` |
| Бейс-лайн `Q3a` (`RM-015`, `idx_booking_space_id`) | `booking` | 1 (вся) | 0.221 | 2.449 | 3 011 | 3 000 чтений кучи |
| **`P1b` Static pruning + локальный индекс** | `booking_part` | **1 из 14** (`2025_07`) | 0.368 | **0.346** | **253** | **7.1× быстрее**, компактные локальные индексы |

**Эксплуатационный выигрыш партиционирования (жизненный цикл данных):** при росте истории за 3–5 лет удаление/архивация устаревшего месяца в `booking_part` выполняется мгновенной метаданной операцией `ALTER TABLE booking_part DETACH PARTITION booking_part_2025_01;` + `DROP TABLE` — без массового `DELETE`, без раздувания таблицы (`bloat`) и без тяжёлого `VACUUM`.

---

## Часть 5. Итоговые рекомендации и воспроизведение

### 5.1 Рекомендуемый индексный профиль для продакшена «Coworking Hub»

Все 6 индексов в ПР 6 строились для сравнительного исследования, однако в реальной эксплуатации **не следует держать дублирующие индексы одновременно** из-за накладных расходов на `INSERT`/`UPDATE` (write amplification) и роста объёма WAL. Оптимальный минимальный набор поверх `schema.sql`:

1. **Оставить:**
   - `idx_booking_pending_starts_partial` (`88 kB`) — закрывает очередь `pending` (`Q2`, ускорение **35×**) практически с нулевой ценой на запись (покрывает лишь 1% строк).
   - `idx_booking_starts_btree` (`2 016 kB`) — либо `idx_booking_starts_brin` (`24 kB`) на архивных/append-only таблицах — закрывает календарные выборки и сводные отчёты (`Q1b`, `Q3b`, ускорение **4×–16×**).
   - `idx_booking_period_gist` (`24 MB`) — подключать только если бизнесу действительно нужен полноисторический поиск пересечений `&&` по неактивным статусам (`Q1a`); для активных броней уже работает `excl_booking_no_overlap`.
   - Покрывающий индекс `(space_id, lower(booking_period)) INCLUDE (...)` (`Q3a`, ускорение **44.5×**) оправдан при высокой частоте аналитических дашбордов по конкретным комнатам; при этом на партиционированной схеме выгоднее вынести `starts_at` в обычный столбец (или `GENERATED STORED`), чтобы `INCLUDE (guests_count)` давал `Index Only Scan` без дублирования `booking_period` и занимал в ~3 раза меньше места.
2. **Не дублировать:** `idx_booking_status_starts_btree` (`2 704 kB`) избыточен при наличии частичного индекса на `pending` и бесполезен для частого статуса `completed` (75%).
3. **Партиционирование по месяцам (`booking_part`)** внедрять при росте `booking` свыше нескольких миллионов строк / десятков гигабайт, строго соблюдая правило sargable-предикатов (`starts_at >= ... AND starts_at < ...`, без `date_trunc` на столбце).

### 5.2 Инструкция по полному воспроизведению экспериментов

```bash
# 1. Применить DDL-схему
docker compose exec -T db psql -U app -d coworking -v ON_ERROR_STOP=1 < schema.sql

# 2. Сгенерировать 300 000 бронирований + VACUUM ANALYZE + статистика
docker compose exec -T db psql -U app -d coworking -v ON_ERROR_STOP=1 < queries/06_generate_data.sql

# 3. Замерить бейслайн ДО, 6 вариантов индексов ПОСЛЕ, антипример и размеры
docker compose exec -T db psql -U app -d coworking -v ON_ERROR_STOP=1 < queries/06_queries_and_indexes.sql

# 4. Развернуть партиционированную таблицу booking_part и проверить pruning
docker compose exec -T db psql -U app -d coworking -v ON_ERROR_STOP=1 < queries/06_partitioning.sql
```
