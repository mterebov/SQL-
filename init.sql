-- Стартовый каркас БД для сети коворкингов «Coworking Hub» (Практика 1 / Практика 4).
-- Выполняется автоматически при первой инициализации контейнера PostgreSQL.

-- Пользователи системы (гости, резиденты, сотрудники, администраторы)
CREATE TABLE IF NOT EXISTS app_user (
    user_id    BIGSERIAL PRIMARY KEY,
    email      TEXT        NOT NULL UNIQUE CHECK (position('@' in email) > 1),
    full_name  TEXT        NOT NULL CHECK (btrim(full_name) <> ''),
    role       TEXT        NOT NULL DEFAULT 'member'
                           CHECK (role IN ('guest', 'member', 'staff', 'admin')),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Пространства коворкинга, доступные для бронирования
CREATE TABLE IF NOT EXISTS space (
    space_id    BIGSERIAL PRIMARY KEY,
    code        TEXT          NOT NULL UNIQUE,
    name        TEXT          NOT NULL,
    capacity    INT           NOT NULL CHECK (capacity > 0),
    hourly_rate NUMERIC(10,2) NOT NULL DEFAULT 0 CHECK (hourly_rate >= 0)
);

-- Бронирования пространств пользователями
CREATE TABLE IF NOT EXISTS booking (
    booking_id BIGSERIAL PRIMARY KEY,
    space_id   BIGINT      NOT NULL REFERENCES space(space_id) ON DELETE RESTRICT,
    user_id    BIGINT      NOT NULL REFERENCES app_user(user_id) ON DELETE RESTRICT,
    starts_at  TIMESTAMPTZ NOT NULL,
    ends_at    TIMESTAMPTZ NOT NULL,
    status     TEXT        NOT NULL DEFAULT 'pending'
                           CHECK (status IN ('pending', 'confirmed', 'checked_in', 'completed', 'cancelled', 'expired')),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT chk_booking_time_range CHECK (ends_at > starts_at)
);
