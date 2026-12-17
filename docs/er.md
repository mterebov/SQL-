# ER-моделирование системы «Coworking Hub»

В документе представлены концептуальная и логическая ER-модели базы данных системы бронирования пространств и услуг сети коворкингов **«Coworking Hub»**, а также обоснование ключевых проектных решений.

### Используемая нотация (Crow's Foot)
- `||` — ровно один (`1..1`, обязательное участие);
- `|o` / `o|` — ноль или один (`0..1`, необязательное участие);
- `|{` / `}|` — один или более (`1..N`, обязательное участие);
- `o{` / `}o` — ноль или более (`0..N`, необязательное участие);
- сплошная линия (`--`) — **идентифицирующая связь** (первичный ключ родительской сущности входит в составной первичный ключ дочерней);
- пунктирная линия (`..`) — **неидентифицирующая связь** (внешний ключ является неключевым атрибутом дочерней сущности);
- двойная внешняя рамка на векторных диаграммах — **слабая сущность** (`user_phone`, `payment_item`).

> **Форматы диаграмм:** основные векторные диаграммы (`er_conceptual.svg`, `er_logical.svg`) отображают точные типы PostgreSQL (`BIGSERIAL`, `NUMERIC(10,2)`, `CHAR(3)`, `TSTZRANGE`), правила `ON DELETE` и связи строго от поля к полю. Дополнительно приведены исходник [docs/er.dbml](./er.dbml) для [dbdiagram.io](https://dbdiagram.io/d) и текстовые блоки Mermaid `erDiagram` (в них синтаксис допускает только базовые имена типов без параметров в скобках).

---

## 1. Концептуальная ER-модель

На концептуальном уровне отражены основные сущности предметной области и естественные бизнес-связи до нормализации и разрешения связи «многие-ко-многим»:
- у сущности `APP_USER` присутствует **многозначный атрибут** `phones` (несколько контактных номеров у одного пользователя);
- между `BOOKING` и `AMENITY` действует прямая связь **M:N** (`включает (M:N)`), обладающая собственными атрибутами количества и цены на момент бронирования;
- сущность `SPACE` имеет **рекурсивную связь** иерархии локаций;
- сущность `PAYMENT_ITEM` является **слабой сущностью**, идентифицируемой через `PAYMENT`.

![Концептуальная ER-диаграмма (Crow's Foot)](./er_conceptual.svg)

<details>
<summary>Исходный код в Mermaid <code>erDiagram</code></summary>

```mermaid
erDiagram
    APP_USER {
        bigint user_id PK
        text email UK
        text full_name
        text role
        boolean is_active
        text phones "многозначный атрибут"
    }

    SPACE {
        bigint space_id PK
        text code UK
        text name
        text space_type
        boolean is_bookable
        int capacity
        numeric hourly_rate
        text status
    }

    BOOKING {
        bigint booking_id PK
        text booking_code UK
        tstzrange booking_period
        int guests_count
        text status
    }

    AMENITY {
        bigint amenity_id PK
        text sku UK
        text name
        numeric unit_price
        boolean is_active
    }

    PAYMENT {
        bigint payment_id PK
        text external_tx_id UK
        numeric amount
        char currency
        text status
        timestamptz paid_at
    }

    PAYMENT_ITEM {
        smallint item_no PK "частичный ключ"
        text description
        int quantity
        numeric line_amount
    }

    SPACE |o..o{ SPACE : "содержит (иерархия, space_id)"
    SPACE ||..o{ BOOKING : "бронируется в (space_id)"
    APP_USER ||..o{ BOOKING : "создаёт (user_id)"
    APP_USER |o..o{ BOOKING : "оформляет check-in (user_id)"
    BOOKING }o..o{ AMENITY : "включает M:N (booking_id <-> amenity_id: quantity, unit_price_at_booking)"
    BOOKING ||..o{ PAYMENT : "оплачивается через (booking_id)"
    PAYMENT ||--|{ PAYMENT_ITEM : "состоит из (payment_id -> item_no)"
```

</details>

При переходе от концептуальной модели к логической выполняются два обязательных преобразования:
1. **Приведение к 1НФ:** многозначный атрибут `APP_USER.phones` выносится в слабую сущность `USER_PHONE` с составным ключом `(user_id, phone)`.
2. **Разрешение связи M:N:** связь `BOOKING }o..o{ AMENITY` разворачивается через ассоциативную сущность `BOOKING_AMENITY` с составным ключом `(booking_id, amenity_id)` и атрибутами связи `quantity`, `unit_price_at_booking`.

---

## 2. Полная логическая ER-диаграмма

Логическая модель включает все 8 сущностей реляционного ядра с точным перечнем столбцов, типов PostgreSQL, ключей (`PK`, `FK`, `UK`), правил `ON DELETE` и связей строго от поля к полю.

![Логическая ER-диаграмма со связями по полям (Crow's Foot)](./er_logical.svg)

> Интерактивная схема также доступна в формате DBML — [docs/er.dbml](./er.dbml) (достаточно вставить содержимое файла на [dbdiagram.io](https://dbdiagram.io/d)).

<details>
<summary>Исходный код в Mermaid <code>erDiagram</code></summary>

```mermaid
erDiagram
    APP_USER {
        bigint user_id PK "суррогатный PK"
        text email UK "NOT NULL"
        text full_name "NOT NULL"
        text role "guest, member, staff, admin"
        boolean is_active "DEFAULT true"
        timestamptz created_at "DEFAULT now"
    }

    USER_PHONE {
        bigint user_id PK,FK "ON DELETE CASCADE"
        text phone PK "формат E.164"
        boolean is_primary "не более одного true"
    }

    SPACE {
        bigint space_id PK "суррогатный PK"
        bigint parent_space_id FK "NULL, рекурсивная FK"
        text code UK "NOT NULL"
        text name "NOT NULL"
        text space_type "branch, zone, desk, meeting_room, conference_hall"
        boolean is_bookable "DEFAULT true"
        int capacity "NULL или положительное"
        numeric hourly_rate "DEFAULT 0, неотрицат."
        text status "active, maintenance, archived"
    }

    BOOKING {
        bigint booking_id PK "суррогатный PK"
        text booking_code UK "NOT NULL"
        bigint space_id FK "ON DELETE RESTRICT"
        bigint user_id FK "ON DELETE RESTRICT"
        bigint checked_in_by FK "NULL, ON DELETE SET NULL"
        tstzrange booking_period "NOT NULL, EXCLUDE GiST"
        int guests_count "DEFAULT 1, положительное"
        text status "pending, confirmed, checked_in, completed, cancelled, expired"
        timestamptz created_at "DEFAULT now"
    }

    AMENITY {
        bigint amenity_id PK "суррогатный PK"
        text sku UK "NOT NULL"
        text name "NOT NULL"
        numeric unit_price "неотрицательное"
        boolean is_active "DEFAULT true"
    }

    BOOKING_AMENITY {
        bigint booking_id PK,FK "ON DELETE CASCADE"
        bigint amenity_id PK,FK "ON DELETE RESTRICT"
        int quantity "DEFAULT 1, положительное"
        numeric unit_price_at_booking "неотрицательное"
    }

    PAYMENT {
        bigint payment_id PK "суррогатный PK"
        text external_tx_id UK "NOT NULL"
        bigint booking_id FK "ON DELETE RESTRICT"
        numeric amount "положительное"
        char currency "RUB, USD, EUR"
        text status "pending, paid, failed, refunded"
        timestamptz paid_at "NULL, обязателен при paid"
        timestamptz created_at "DEFAULT now"
    }

    PAYMENT_ITEM {
        bigint payment_id PK,FK "ON DELETE CASCADE"
        smallint item_no PK "дискриминатор, положительный"
        text description "NOT NULL"
        int quantity "DEFAULT 1, положительное"
        numeric line_amount "неотрицательное"
    }

    APP_USER ||--o{ USER_PHONE : "имеет телефон (user_id -> user_phone.user_id)"
    SPACE |o..o{ SPACE : "содержит (space_id -> space.parent_space_id)"
    SPACE ||..o{ BOOKING : "бронируется в (space_id -> booking.space_id)"
    APP_USER ||..o{ BOOKING : "создаёт (user_id -> booking.user_id)"
    APP_USER |o..o{ BOOKING : "оформляет check-in (user_id -> booking.checked_in_by)"
    BOOKING ||--o{ BOOKING_AMENITY : "включает (booking_id -> booking_amenity.booking_id)"
    AMENITY ||--o{ BOOKING_AMENITY : "добавлена в (amenity_id -> booking_amenity.amenity_id)"
    BOOKING ||..o{ PAYMENT : "оплачивается через (booking_id -> payment.booking_id)"
    PAYMENT ||--|{ PAYMENT_ITEM : "детализируется в (payment_id -> payment_item.payment_id)"
```

</details>

---

## 3. Спецификация сущностей и точные типы PostgreSQL

| Сущность | Столбец | Тип PostgreSQL | Ключ / Ограничения |
|---|---|---|---|
| `app_user` | `user_id` | `BIGSERIAL` | `PRIMARY KEY` |
| | `email` | `TEXT` | `NOT NULL UNIQUE`, `CHECK` (формат с `@`) |
| | `full_name` | `TEXT` | `NOT NULL`, `CHECK` (непустой после `trim`) |
| | `role` | `TEXT` | `NOT NULL DEFAULT 'member'`, `CHECK (role IN ('guest', 'member', 'staff', 'admin'))` |
| | `is_active` | `BOOLEAN` | `NOT NULL DEFAULT true` |
| | `created_at` | `TIMESTAMPTZ` | `NOT NULL DEFAULT now()` |
| `user_phone` | `user_id` | `BIGINT` | `PRIMARY KEY (user_id, phone)`, `NOT NULL`, `FK -> app_user(user_id) ON DELETE CASCADE` |
| | `phone` | `TEXT` | `PRIMARY KEY (user_id, phone)`, `NOT NULL`, `CHECK (phone ~ '^\+[0-9]{10,15}$')` |
| | `is_primary` | `BOOLEAN` | `NOT NULL DEFAULT false`, частичный `UNIQUE (user_id) WHERE (is_primary)` |
| `space` | `space_id` | `BIGSERIAL` | `PRIMARY KEY` |
| | `parent_space_id` | `BIGINT` | `NULL`, `FK -> space(space_id) ON DELETE RESTRICT`, `CHECK (parent_space_id <> space_id)` |
| | `code` | `TEXT` | `NOT NULL UNIQUE` (напр. `'MSK-F2-A101'`) |
| | `name` | `TEXT` | `NOT NULL` |
| | `space_type` | `TEXT` | `NOT NULL`, `CHECK (space_type IN ('branch', 'zone', 'desk', 'meeting_room', 'conference_hall'))` |
| | `is_bookable` | `BOOLEAN` | `NOT NULL DEFAULT true` |
| | `capacity` | `INT` | `NULL`, `CHECK`: обязательно `> 0` при `is_bookable = true`; если задано — `> 0` |
| | `hourly_rate` | `NUMERIC(10,2)` | `NOT NULL DEFAULT 0`, `CHECK (hourly_rate >= 0)` |
| | `status` | `TEXT` | `NOT NULL DEFAULT 'active'`, `CHECK (status IN ('active', 'maintenance', 'archived'))` |
| `booking` | `booking_id` | `BIGSERIAL` | `PRIMARY KEY` |
| | `booking_code` | `TEXT` | `NOT NULL UNIQUE` (напр. `'BK-2026-0001'`) |
| | `space_id` | `BIGINT` | `NOT NULL`, `FK -> space(space_id) ON DELETE RESTRICT` |
| | `user_id` | `BIGINT` | `NOT NULL`, `FK -> app_user(user_id) ON DELETE RESTRICT` |
| | `checked_in_by` | `BIGINT` | `NULL`, `FK -> app_user(user_id) ON DELETE SET NULL` |
| | `booking_period` | `TSTZRANGE` | `NOT NULL`, полуоткрытый `[starts_at, ends_at)`, непустой, обе границы заданы, `upper > lower`; `EXCLUDE USING gist (space_id WITH =, booking_period WITH &&) WHERE (status IN ('pending', 'confirmed', 'checked_in'))` |
| | `guests_count` | `INT` | `NOT NULL DEFAULT 1`, `CHECK (guests_count > 0)` |
| | `status` | `TEXT` | `NOT NULL DEFAULT 'pending'`, `CHECK (status IN ('pending', 'confirmed', 'checked_in', 'completed', 'cancelled', 'expired'))` |
| | `created_at` | `TIMESTAMPTZ` | `NOT NULL DEFAULT now()` |
| `amenity` | `amenity_id` | `BIGSERIAL` | `PRIMARY KEY` |
| | `sku` | `TEXT` | `NOT NULL UNIQUE` (напр. `'EQ-PROJ-4K'`) |
| | `name` | `TEXT` | `NOT NULL` |
| | `unit_price` | `NUMERIC(10,2)` | `NOT NULL`, `CHECK (unit_price >= 0)` |
| | `is_active` | `BOOLEAN` | `NOT NULL DEFAULT true` |
| `booking_amenity` | `booking_id` | `BIGINT` | `PRIMARY KEY (booking_id, amenity_id)`, `NOT NULL`, `FK -> booking(booking_id) ON DELETE CASCADE` |
| | `amenity_id` | `BIGINT` | `PRIMARY KEY (booking_id, amenity_id)`, `NOT NULL`, `FK -> amenity(amenity_id) ON DELETE RESTRICT` |
| | `quantity` | `INT` | `NOT NULL DEFAULT 1`, `CHECK (quantity > 0)` |
| | `unit_price_at_booking` | `NUMERIC(10,2)` | `NOT NULL`, `CHECK (unit_price_at_booking >= 0)` |
| `payment` | `payment_id` | `BIGSERIAL` | `PRIMARY KEY` |
| | `external_tx_id` | `TEXT` | `NOT NULL UNIQUE` |
| | `booking_id` | `BIGINT` | `NOT NULL`, `FK -> booking(booking_id) ON DELETE RESTRICT` |
| | `amount` | `NUMERIC(10,2)` | `NOT NULL`, `CHECK (amount > 0)` |
| | `currency` | `CHAR(3)` | `NOT NULL DEFAULT 'RUB'`, `CHECK (currency IN ('RUB', 'USD', 'EUR'))` |
| | `status` | `TEXT` | `NOT NULL DEFAULT 'pending'`, `CHECK (status IN ('pending', 'paid', 'failed', 'refunded'))` |
| | `paid_at` | `TIMESTAMPTZ` | `NULL`, `CHECK (status <> 'paid' OR paid_at IS NOT NULL)` |
| | `created_at` | `TIMESTAMPTZ` | `NOT NULL DEFAULT now()` |
| `payment_item` | `payment_id` | `BIGINT` | `PRIMARY KEY (payment_id, item_no)`, `NOT NULL`, `FK -> payment(payment_id) ON DELETE CASCADE` |
| | `item_no` | `SMALLINT` | `PRIMARY KEY (payment_id, item_no)`, `NOT NULL`, `CHECK (item_no > 0)` |
| | `description` | `TEXT` | `NOT NULL` |
| | `quantity` | `INT` | `NOT NULL DEFAULT 1`, `CHECK (quantity > 0)` |
| | `line_amount` | `NUMERIC(10,2)` | `NOT NULL`, `CHECK (line_amount >= 0)` |

---

## 4. Кардинальность и обязательность связей

| Связь (A → B) | Нотация Crow's Foot | Тип связи | Левый маркер (B → A, сколько A на один B) | Правый маркер (A → B, сколько B на один A) | Ссылочная целостность |
|---|---|---|---|---|---|
| `app_user` → `user_phone` | `APP_USER \|\|--o{ USER_PHONE` | Идентифицирующая 1:N | `1..1` (у телефона ровно один пользователь) | `0..N` (у пользователя может не быть телефонов) | `ON DELETE CASCADE` |
| `space` → `space` | `SPACE \|o..o{ SPACE` | Рекурсивная неидентифицирующая 1:N | `0..1` (корневой филиал не имеет родителя) | `0..N` (листовой объект не имеет дочерних узлов) | `ON DELETE RESTRICT` |
| `space` → `booking` | `SPACE \|\|..o{ BOOKING` | Неидентифицирующая 1:N | `1..1` (бронь всегда привязана к пространству) | `0..N` (пространство может не иметь броней) | `ON DELETE RESTRICT` |
| `app_user` → `booking` (`user_id`) | `APP_USER \|\|..o{ BOOKING` | Неидентифицирующая 1:N | `1..1` (у брони ровно один автор-клиент) | `0..N` (пользователь может не иметь броней) | `ON DELETE RESTRICT` |
| `app_user` → `booking` (`checked_in_by`) | `APP_USER \|o..o{ BOOKING` | Неидентифицирующая 1:N | `0..1` (до `check-in` поле равно `NULL`) | `0..N` (сотрудник регистрирует ноль и более прибытий) | `ON DELETE SET NULL` |
| `booking` → `booking_amenity` | `BOOKING \|\|--o{ BOOKING_AMENITY` | Идентифицирующая 1:N (часть M:N) | `1..1` (позиция принадлежит ровно одной брони) | `0..N` (бронь может не содержать допуслуг) | `ON DELETE CASCADE` |
| `amenity` → `booking_amenity` | `AMENITY \|\|--o{ BOOKING_AMENITY` | Идентифицирующая 1:N (часть M:N) | `1..1` (позиция ссылается на одну услугу) | `0..N` (услуга может ни разу не заказываться) | `ON DELETE RESTRICT` |
| `booking` → `payment` | `BOOKING \|\|..o{ PAYMENT` | Неидентифицирующая 1:N | `1..1` (платёж относится ровно к одной брони) | `0..N` (у брони может быть 0, 1 или несколько платёжных попыток) | `ON DELETE RESTRICT` |
| `payment` → `payment_item` | `PAYMENT \|\|--\|{ PAYMENT_ITEM` | Идентифицирующая 1:N (слабая сущность) | `1..1` (строка чека существует только в составе платежа) | `1..N` (чек платежа содержит не менее одной позиции) | `ON DELETE CASCADE` |

---

## 5. Обоснование модельных и архитектурных решений

### 5.1. Разрешение связи «многие-ко-многим» (`booking` ↔ `amenity` → `booking_amenity`)
Одно бронирование может включать несколько дополнительных услуг или единиц оборудования, а одна и та же услуга из каталога `amenity` может заказываться в произвольном количестве бронирований. В реляционной модели связь M:N разрешена через ассоциативную сущность `booking_amenity`:
- составной первичный ключ `(booking_id, amenity_id)` гарантирует, что одна и та же услуга не дублируется двумя отдельными строками в рамках одной брони (при заказе нескольких единиц увеличивается `quantity`);
- атрибут `unit_price_at_booking` фиксирует цену услуги на момент оформления брони, предотвращая искажение исторических расчётов при последующем изменении прайс-листа `amenity.unit_price`;
- правило `ON DELETE CASCADE` по `booking_id` обеспечивает совместное удаление дочерних строк при удалении черновика брони, а `ON DELETE RESTRICT` по `amenity_id` запрещает удаление используемой услуги из справочника (вместо удаления выставляется `amenity.is_active = false`).

### 5.2. Рекурсивная связь и иерархия пространств (`space.parent_space_id`)
Локации сети образуют дерево переменной вложенности: `branch` (филиал) → `zone` (этаж / зона) → `desk` / `meeting_room` / `conference_hall` (бронируемые помещения). Выбор единой таблицы `space` с рекурсивным внешним ключом `parent_space_id` (паттерн *Adjacency List*) даёт следующие преимущества:
- единая модель адресации и агрегации: аналитические запросы по филиалу, этажу или отдельной комнате строятся единообразно с помощью рекурсивного CTE (`WITH RECURSIVE`);
- гибкость структуры: допускаются как трёхуровневые филиалы (филиал → этаж → комната), так и упрощённые или более глубокие подразделения (филиал → корпус → этаж → зона → место) без изменения DDL;
- целостность иерархии обеспечивается необязательным родителем (`NULL` для корневых филиалов), запретом прямой самоссылки `CHECK (parent_space_id <> space_id)` и `ON DELETE RESTRICT`, не позволяющим удалить филиал или зону, пока внутри числятся дочерние пространства.

### 5.3. Слабые сущности и вынесенный многозначный атрибут (`payment_item`, `user_phone`)
- **`payment_item` (слабая сущность):** строка чека не имеет самостоятельного глобального идентификатора и бизнес-смысла вне своего платежа. Она идентифицируется через родительский `payment_id` и локальный частичный ключ (дискриминатор) `item_no` (`SMALLINT > 0`), образуя составной PK `(payment_id, item_no)`. Связь является идентифицирующей (`ON DELETE CASCADE`), а обязательность `1..N` со стороны `payment` отражает требование, что каждый платёж расшифрован хотя бы одной позицией.
- **`user_phone` (вынесенный многозначный атрибут, слабая сущность):** на концептуальном уровне пользователь может иметь несколько контактных телефонов (`phones`). Хранение списка номеров в одном столбце нарушило бы первую нормальную форму (1НФ), затруднило бы проверку формата и поиск по номеру. Вынесение в слабую сущность `user_phone` с составным PK `(user_id, phone)` и `ON DELETE CASCADE` приводит модель к 1НФ, позволяет валидировать каждый номер регулярным выражением `^\+[0-9]{10,15}$` и гарантировать не более одного основного телефона на пользователя через частичный уникальный индекс `WHERE (is_primary)`.

### 5.4. Выбор ключевых атрибутов (PK, UK и составные ключи)
- **Суррогатные первичные ключи (`BIGSERIAL`)** выбраны для всех пяти сильных сущностей (`app_user`, `space`, `booking`, `amenity`, `payment`). Это обеспечивает неизменность первичного ключа при корректировке бизнес-атрибутов (например, смена `app_user.email` или переименование кода помещения `space.code`), а также компактность и высокую производительность `BIGINT` во внешних ключах, B-Tree- и GiST-индексах.
- **Альтернативные естественные ключи (`UNIQUE`)** сохранены для всех пяти сильных сущностей (`app_user.email`, `space.code`, `booking.booking_code`, `amenity.sku`, `payment.external_tx_id`), что исключает логическое дублирование сущностей и обеспечивает идемпотентность интеграций (в частности, повторной доставки вебхуков по `external_tx_id`).
- **Составные первичные ключи** применены в слабых и ассоциативной сущностях (`user_phone(user_id, phone)`, `booking_amenity(booking_id, amenity_id)`, `payment_item(payment_id, item_no)`), так как эти таблицы не выступают родителями для внешних ключей других сущностей, а составной PK одновременно служит естественным ограничением уникальности без затрат на дополнительный суррогатный столбец и второй индекс.
