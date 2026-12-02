-- Полная DDL-схема системы бронирования сети коворкингов «Coworking Hub» (Практика 2, Часть 2).
-- Может применяться как на пустую БД, так и поверх стартового каркаса init.sql.

BEGIN;

-- Требуется для комбинированного GiST-индекса (BIGINT + TSTZRANGE) в EXCLUDE-ограничении
CREATE EXTENSION IF NOT EXISTS btree_gist;

-- Очистка таблиц в порядке зависимостей для воспроизводимого повторного развёртывания
DROP TABLE IF EXISTS
    payment_item,
    payment,
    booking_amenity,
    amenity,
    booking,
    space,
    user_phone,
    app_user
CASCADE;

-- =============================================================================
-- 1. app_user — учётные записи пользователей системы
-- =============================================================================
CREATE TABLE app_user (
    user_id    BIGSERIAL   CONSTRAINT pk_app_user PRIMARY KEY,
    email      TEXT        NOT NULL
                           CONSTRAINT uq_app_user_email UNIQUE
                           CONSTRAINT chk_app_user_email CHECK (email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
    full_name  TEXT        NOT NULL
                           CONSTRAINT chk_app_user_full_name CHECK (btrim(full_name) <> ''),
    role       TEXT        NOT NULL DEFAULT 'member'
                           CONSTRAINT chk_app_user_role CHECK (role IN ('guest', 'member', 'staff', 'admin')),
    is_active  BOOLEAN     NOT NULL DEFAULT true,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

COMMENT ON TABLE app_user IS 'Учётные записи пользователей системы «Coworking Hub» (гости, резиденты, сотрудники, администраторы).';
COMMENT ON COLUMN app_user.email IS 'Уникальный адрес электронной почты пользователя (альтернативный ключ).';
COMMENT ON COLUMN app_user.is_active IS 'Признак активности учётной записи; для сохранения истории броней используется мягкая деактивация.';

-- =============================================================================
-- 2. user_phone — контактные телефоны пользователя (вынесенный многозначный атрибут)
-- =============================================================================
CREATE TABLE user_phone (
    -- ON DELETE CASCADE: слабая сущность — контактные телефоны не имеют смысла без владельца
    user_id    BIGINT  NOT NULL
                       CONSTRAINT fk_user_phone_user REFERENCES app_user(user_id) ON DELETE CASCADE,
    phone      TEXT    NOT NULL
                       CONSTRAINT chk_user_phone_format CHECK (phone ~ '^\+[0-9]{10,15}$'),
    is_primary BOOLEAN NOT NULL DEFAULT false,
    CONSTRAINT pk_user_phone PRIMARY KEY (user_id, phone)
);

-- Не более одного основного номера телефона на пользователя
CREATE UNIQUE INDEX uq_user_phone_primary
    ON user_phone (user_id)
    WHERE is_primary;

COMMENT ON TABLE user_phone IS 'Контактные номера телефонов пользователей (вынесенный многозначный атрибут, слабая сущность).';
COMMENT ON COLUMN user_phone.phone IS 'Номер телефона в международном формате E.164 (+ и от 10 до 15 цифр).';
COMMENT ON COLUMN user_phone.is_primary IS 'Флаг основного номера; уникальность на пользователя обеспечена частичным индексом uq_user_phone_primary.';

-- =============================================================================
-- 3. space — рекурсивная иерархия локаций и пространств коворкинга
-- =============================================================================
CREATE TABLE space (
    space_id        BIGSERIAL     CONSTRAINT pk_space PRIMARY KEY,
    -- ON DELETE RESTRICT: нельзя удалить филиал или зону, пока внутри существуют дочерние пространства
    parent_space_id BIGINT        NULL
                                  CONSTRAINT fk_space_parent REFERENCES space(space_id) ON DELETE RESTRICT,
    code            TEXT          NOT NULL
                                  CONSTRAINT uq_space_code UNIQUE
                                  CONSTRAINT chk_space_code CHECK (btrim(code) <> ''),
    name            TEXT          NOT NULL
                                  CONSTRAINT chk_space_name CHECK (btrim(name) <> ''),
    space_type      TEXT          NOT NULL
                                  CONSTRAINT chk_space_type CHECK (space_type IN ('branch', 'zone', 'desk', 'meeting_room', 'conference_hall')),
    is_bookable     BOOLEAN       NOT NULL DEFAULT true,
    capacity        INT           NULL
                                  CONSTRAINT chk_space_capacity CHECK (capacity IS NULL OR capacity > 0),
    hourly_rate     NUMERIC(10,2) NOT NULL DEFAULT 0
                                  CONSTRAINT chk_space_hourly_rate CHECK (hourly_rate >= 0),
    status          TEXT          NOT NULL DEFAULT 'active'
                                  CONSTRAINT chk_space_status CHECK (status IN ('active', 'maintenance', 'archived')),
    CONSTRAINT chk_space_not_self_parent CHECK (parent_space_id IS NULL OR parent_space_id <> space_id),
    -- Для любого доступного к бронированию пространства вместимость должна быть указана явно
    CONSTRAINT chk_space_bookable_capacity CHECK (NOT is_bookable OR capacity IS NOT NULL)
);

CREATE INDEX idx_space_parent_space_id ON space (parent_space_id);

COMMENT ON TABLE space IS 'Иерархический справочник локаций и пространств (филиал -> зона -> рабочее место / переговорная / зал).';
COMMENT ON COLUMN space.parent_space_id IS 'Рекурсивная ссылка на родительскую локацию (NULL для корневых филиалов).';
COMMENT ON COLUMN space.is_bookable IS 'Признак возможности прямого бронирования (false для филиалов и общих зон).';

-- =============================================================================
-- 4. booking — бронирования пространств
-- =============================================================================
CREATE TABLE booking (
    booking_id     BIGSERIAL   CONSTRAINT pk_booking PRIMARY KEY,
    booking_code   TEXT        NOT NULL
                               CONSTRAINT uq_booking_code UNIQUE
                               CONSTRAINT chk_booking_code CHECK (booking_code ~ '^BK-[0-9]{4}-[0-9]{4,}$'),
    -- ON DELETE RESTRICT: нельзя удалять помещение с историей бронирований
    space_id       BIGINT      NOT NULL
                               CONSTRAINT fk_booking_space REFERENCES space(space_id) ON DELETE RESTRICT,
    -- ON DELETE RESTRICT: сохранение истории бронирований клиента
    user_id        BIGINT      NOT NULL
                               CONSTRAINT fk_booking_user REFERENCES app_user(user_id) ON DELETE RESTRICT,
    -- ON DELETE SET NULL: при удалении учётной записи сотрудника факт check-in и сама бронь сохраняются
    checked_in_by  BIGINT      NULL
                               CONSTRAINT fk_booking_checked_in_by REFERENCES app_user(user_id) ON DELETE SET NULL,
    booking_period TSTZRANGE   NOT NULL,
    guests_count   INT         NOT NULL DEFAULT 1
                               CONSTRAINT chk_booking_guests_count CHECK (guests_count > 0),
    status         TEXT        NOT NULL DEFAULT 'pending'
                               CONSTRAINT chk_booking_status CHECK (status IN ('pending', 'confirmed', 'checked_in', 'completed', 'cancelled', 'expired')),
    created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    -- Полуоткрытый непустой интервал [start, end) позволяет стыковать смежные брони без конфликта
    CONSTRAINT chk_booking_period_valid CHECK (
        NOT isempty(booking_period)
        AND lower(booking_period) IS NOT NULL
        AND upper(booking_period) IS NOT NULL
        AND lower_inc(booking_period)
        AND NOT upper_inc(booking_period)
    ),
    -- Запрет пересечения активных бронирований одного пространства во времени
    CONSTRAINT excl_booking_no_overlap EXCLUDE USING gist (
        space_id WITH =,
        booking_period WITH &&
    ) WHERE (status IN ('pending', 'confirmed', 'checked_in'))
);

CREATE INDEX idx_booking_space_id ON booking (space_id);
CREATE INDEX idx_booking_user_id ON booking (user_id);
CREATE INDEX idx_booking_checked_in_by ON booking (checked_in_by);

COMMENT ON TABLE booking IS 'Бронирования пространств с контролем непересечения активных интервалов на уровне СУБД.';
COMMENT ON COLUMN booking.booking_code IS 'Бизнес-код бронирования формата BK-YYYY-NNNN (альтернативный ключ).';
COMMENT ON COLUMN booking.booking_period IS 'Полуоткрытый интервал времени бронирования [starts_at, ends_at) с часовым поясом.';
COMMENT ON COLUMN booking.checked_in_by IS 'Сотрудник, оформивший заселение клиента (вторая связь с app_user; NULL до check-in или при удалении сотрудника).';

-- =============================================================================
-- 5. amenity — справочник дополнительных услуг и оборудования
-- =============================================================================
CREATE TABLE amenity (
    amenity_id BIGSERIAL     CONSTRAINT pk_amenity PRIMARY KEY,
    sku        TEXT          NOT NULL
                             CONSTRAINT uq_amenity_sku UNIQUE
                             CONSTRAINT chk_amenity_sku CHECK (btrim(sku) <> ''),
    name       TEXT          NOT NULL
                             CONSTRAINT chk_amenity_name CHECK (btrim(name) <> ''),
    unit_price NUMERIC(10,2) NOT NULL
                             CONSTRAINT chk_amenity_unit_price CHECK (unit_price >= 0),
    is_active  BOOLEAN       NOT NULL DEFAULT true
);

COMMENT ON TABLE amenity IS 'Справочник дополнительных услуг и оборудования (проекторы, кофе-брейки, гостевой доступ).';
COMMENT ON COLUMN amenity.sku IS 'Уникальный артикул услуги (альтернативный ключ).';

-- =============================================================================
-- 6. booking_amenity — состав дополнительных услуг в бронировании (разрешение M:N)
-- =============================================================================
CREATE TABLE booking_amenity (
    -- ON DELETE CASCADE: состав доп. услуг не существует отдельно от бронирования
    booking_id            BIGINT        NOT NULL
                                        CONSTRAINT fk_booking_amenity_booking REFERENCES booking(booking_id) ON DELETE CASCADE,
    -- ON DELETE RESTRICT: нельзя удалить услугу из справочника, если она фигурирует в бронях
    amenity_id            BIGINT        NOT NULL
                                        CONSTRAINT fk_booking_amenity_amenity REFERENCES amenity(amenity_id) ON DELETE RESTRICT,
    quantity              INT           NOT NULL DEFAULT 1
                                        CONSTRAINT chk_booking_amenity_quantity CHECK (quantity > 0),
    unit_price_at_booking NUMERIC(10,2) NOT NULL
                                        CONSTRAINT chk_booking_amenity_price CHECK (unit_price_at_booking >= 0),
    CONSTRAINT pk_booking_amenity PRIMARY KEY (booking_id, amenity_id)
);

CREATE INDEX idx_booking_amenity_amenity_id ON booking_amenity (amenity_id);

COMMENT ON TABLE booking_amenity IS 'Связующая таблица M:N между бронированиями и дополнительными услугами с фиксацией цены на момент заказа.';
COMMENT ON COLUMN booking_amenity.unit_price_at_booking IS 'Цена за единицу услуги на момент оформления брони (исторический снимок из amenity.unit_price).';

-- =============================================================================
-- 7. payment — платежи и финансовые транзакции по бронированиям
-- =============================================================================
CREATE TABLE payment (
    payment_id     BIGSERIAL     CONSTRAINT pk_payment PRIMARY KEY,
    external_tx_id TEXT          NOT NULL
                                 CONSTRAINT uq_payment_external_tx UNIQUE
                                 CONSTRAINT chk_payment_external_tx CHECK (btrim(external_tx_id) <> ''),
    -- ON DELETE RESTRICT: запрет удаления бронирования при наличии финансовых документов
    booking_id     BIGINT        NOT NULL
                                 CONSTRAINT fk_payment_booking REFERENCES booking(booking_id) ON DELETE RESTRICT,
    amount         NUMERIC(10,2) NOT NULL
                                 CONSTRAINT chk_payment_amount CHECK (amount > 0),
    currency       CHAR(3)       NOT NULL DEFAULT 'RUB'
                                 CONSTRAINT chk_payment_currency CHECK (currency IN ('RUB', 'USD', 'EUR')),
    status         TEXT          NOT NULL DEFAULT 'pending'
                                 CONSTRAINT chk_payment_status CHECK (status IN ('pending', 'paid', 'failed', 'refunded')),
    paid_at        TIMESTAMPTZ   NULL,
    created_at     TIMESTAMPTZ   NOT NULL DEFAULT now(),
    CONSTRAINT chk_payment_paid_at_consistency CHECK (status <> 'paid' OR paid_at IS NOT NULL)
);

CREATE INDEX idx_payment_booking_id ON payment (booking_id);

COMMENT ON TABLE payment IS 'Платежи по бронированиям (поддерживает предоплату, доплаты и возвраты).';
COMMENT ON COLUMN payment.external_tx_id IS 'Идентификатор транзакции во внешнем платёжном шлюзе (альтернативный ключ).';
COMMENT ON COLUMN payment.paid_at IS 'Момент фактической оплаты; обязателен при status = ''paid''.';

-- =============================================================================
-- 8. payment_item — позиции платёжного чека (слабая сущность)
-- =============================================================================
CREATE TABLE payment_item (
    -- ON DELETE CASCADE: слабая сущность — строки чека не существуют без родительского платежа
    payment_id  BIGINT        NOT NULL
                              CONSTRAINT fk_payment_item_payment REFERENCES payment(payment_id) ON DELETE CASCADE,
    item_no     SMALLINT      NOT NULL
                              CONSTRAINT chk_payment_item_no CHECK (item_no > 0),
    description TEXT          NOT NULL
                              CONSTRAINT chk_payment_item_desc CHECK (btrim(description) <> ''),
    quantity    INT           NOT NULL DEFAULT 1
                              CONSTRAINT chk_payment_item_qty CHECK (quantity > 0),
    line_amount NUMERIC(10,2) NOT NULL
                              CONSTRAINT chk_payment_item_amount CHECK (line_amount >= 0),
    CONSTRAINT pk_payment_item PRIMARY KEY (payment_id, item_no)
);

COMMENT ON TABLE payment_item IS 'Позиции детализации платежа / строки чека (слабая сущность с составным ключом payment_id + item_no).';
COMMENT ON COLUMN payment_item.item_no IS 'Порядковый номер позиции внутри конкретного платежа (начиная с 1).';

COMMIT;
