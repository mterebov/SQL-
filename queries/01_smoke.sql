-- Smoke-тест каркасной БД «Coworking Hub» (Практика 1, Задание 5).
-- Выполняется на свежеинициализированной БД после применения init.sql.

-- 1. Проверка версии PostgreSQL
SELECT version();

-- 2. Вставка тестовых пространств (ожидается: INSERT 0 2)
INSERT INTO space (code, name, capacity, hourly_rate) VALUES
    ('MR-101', 'Переговорная «Нева»', 6, 1500.00),
    ('DS-201', 'Рабочее место #201', 1, 350.00);

-- 3. Вставка тестового пользователя (ожидается: INSERT 0 1)
INSERT INTO app_user (email, full_name, role) VALUES
    ('ivan.petrov@coworking.ru', 'Иван Петров', 'member');

-- 4. Вставка тестового бронирования (ожидается: INSERT 0 1)
INSERT INTO booking (space_id, user_id, starts_at, ends_at, status)
VALUES (
    (SELECT space_id FROM space WHERE code = 'MR-101'),
    (SELECT user_id FROM app_user WHERE email = 'ivan.petrov@coworking.ru'),
    '2026-12-10 10:00+03',
    '2026-12-10 12:00+03',
    'confirmed'
);

-- 5. Контрольное чтение всех таблиц каркаса
SELECT * FROM space;
SELECT * FROM app_user;
SELECT * FROM booking;

-- 6. Негативный тест внешнего ключа (FK):
-- Раскомментируйте и выполните отдельно.
-- Ожидаемая ошибка: SQLSTATE 23503 (foreign_key_violation) —
-- нарушено ограничение внешнего ключа на space_id / user_id (несуществующие идентификаторы).
-- INSERT INTO booking (space_id, user_id, starts_at, ends_at)
-- VALUES (999999, 999999, '2026-12-10 10:00+03', '2026-12-10 12:00+03');
