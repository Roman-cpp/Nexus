# Техническое задание: раздел «Библиотека»

**Версия:** 0.2
**Дата:** 2026-10-28
**Статус:** первая версия (этапы 1–2) и часть этапа 3 сделаны, §9

---

## 1. Общее описание

Раздел «Библиотека» внутри Nexus: личный список книг. Книга — это карточка
с названием, авторами и обложкой, у которой есть **ссылка** на внешний ресурс
(магазин, сайт, онлайн-читалка) и/или **загруженный PDF**. Загруженный PDF
читается прямо в Nexus, и раздел помнит, на какой странице остановился.

### 1.1. Цели

- Держать в одном месте все книги: прочитанные, текущие, «на потом».
- Читать свои PDF с любого устройства и продолжать с того же места.
- Вести по книге заметку: конспект, цитаты, мысли.

### 1.2. Принятые решения

| Вопрос | Решение | Почему |
|---|---|---|
| Где живёт раздел | Модуль в `nexus-service`, раздел в `nexus-service-frontend` | Как проекты, мероприятия, вики |
| Хранение PDF | **Своё хранилище** (решение пользователя, 2026-10-28): таблица `library_files`, своя квота `LIBRARY_QUOTA_MB`, не «Диск» | Файл живёт вместе с книгой; удаление в «Диске» не ломает библиотеку; у «Диска» своя семантика шар (токены, лимиты скачиваний) |
| Чтение | **Своя читалка на pdf.js** (решение пользователя, 2026-10-28) | Знаем текущую страницу → прогресс и «продолжить с места»; одинаково на всех браузерах, включая мобильные, где iframe с PDF не работает |
| Группировка | **Полки + статус** (решение пользователя, 2026-10-28): именованные полки, книга может стоять на нескольких; статус чтения — отдельное поле | Полка — «о чём» (Работа, Художка), статус — «что с ней делаю» |
| Форматы | **Только PDF** (решение пользователя, 2026-10-28) | pdf.js покрывает и чтение, и обложку; остальное — §6 |
| Кто видит | Только владелец | Как остальные разделы |
| Заметка | Свой Markdown в книге, `MarkdownEditor` / `Markdown` из ui-kit | Как у мероприятий и проектов |
| Обложка | Для PDF — рендер первой страницы **на фронте** (pdf.js → canvas → WebP), загружается как картинка; можно заменить своей | Серверу не нужны mupdf/poppler в образе |

### 1.3. Вне рамок первой версии

- EPUB, FB2, DJVU и другие форматы.
- Автозаполнение по ISBN (Open Library) и метаданные по ссылке: сервер,
  который сам ходит по пользовательским URL, — это SSRF, нужен отдельный
  продуманный fetcher.
- Выделения и аннотации прямо в тексте PDF.
- Публичные ссылки на книгу, общие полки.
- Импорт из Goodreads / LiveLib.

---

## 2. Сущности

### 2.1. Книга

| Поле | Тип | Обязательное | Описание |
|---|---|---|---|
| title | string ≤ 300 | да | Название |
| authors | string[] ≤ 20 × 200 | нет | Авторы, в порядке как на обложке |
| year | int | нет | Год издания |
| description | string ≤ 5000 | нет | Аннотация, простой текст |
| url | string ≤ 2000 | нет | Ссылка на ресурс с книгой, только `http(s)` |
| status | enum | да | `want` (Хочу прочитать, по умолчанию) / `reading` (Читаю) / `done` (Прочитано) / `dropped` (Брошено) |
| rating | int 1–5 | нет | Оценка |
| started_on / finished_on | `YYYY-MM-DD` | нет | Даты чтения |
| note | Markdown ≤ 100 000 | нет | Заметка по книге |
| file | — | нет | Загруженный PDF (§2.3) |
| cover | — | нет | Обложка (§2.3) |
| current_page / page_count | int | нет | Где остановился и сколько всего страниц (§2.4) |
| shelves | — | нет | Полки (§2.2) |

Книге нужно хотя бы название; ссылка и файл — оба необязательные и не
исключают друг друга («купил на Литрес, но есть и PDF»).

Автоматика статуса (предложение):
- первое открытие PDF в читалке у книги `want` → `reading`, `started_on` = сегодня;
- ручная смена на `done` → `finished_on` = сегодня, если не задано.
Дальше статус меняет только пользователь.

### 2.2. Полка

Название ≤ 100, уникальное у владельца без учёта регистра, цвет (палитра
как у проектов), порядок. Удаление полки книги не удаляет — только снимает
их с полки.

### 2.3. Файл и обложка

- **PDF**: один на книгу, до 100 МБ (§8.1).
  Проверка — по сигнатуре `%PDF-`, а не по расширению. Замена файла
  сбрасывает `current_page` и закладки страниц (с предупреждением).
- **Обложка**: JPEG/PNG/WebP до 5 МБ. SVG не принимаем.
- **Квота** `LIBRARY_QUOTA_MB` (по умолчанию 5120) — на пользователя, PDF
  и обложки вместе. Превышение → `QUOTA_EXCEEDED`, как у вики.

### 2.4. Прогресс и закладки страниц

- `current_page` сохраняет читалка сама: с задержкой ~2 с после смены
  страницы и при закрытии вкладки (`sendBeacon`/`keepalive`).
- `page_count` фронт сообщает при загрузке файла (pdf.js его уже знает);
  сервер принимает как есть, это не секрет.
- **Закладка страницы**: номер страницы + подпись ≤ 200. Список — в боковой
  панели читалки и на странице книги.

---

## 3. Модель данных (nexus-service)

Миграция `000010_library`.

```sql
CREATE TABLE IF NOT EXISTS library_shelves (
    id         TEXT      PRIMARY KEY,
    owner_id   TEXT      NOT NULL,
    name       TEXT      NOT NULL CHECK (length(name) BETWEEN 1 AND 100),
    color      TEXT      NOT NULL DEFAULT 'blue'
               CHECK (color IN ('gray', 'blue', 'green', 'yellow', 'orange', 'red', 'purple')),
    created_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE UNIQUE INDEX IF NOT EXISTS uq_library_shelves_name ON library_shelves (owner_id, lower(name));

CREATE TABLE IF NOT EXISTS library_books (
    id           TEXT      PRIMARY KEY,
    owner_id     TEXT      NOT NULL,
    title        TEXT      NOT NULL CHECK (length(title) BETWEEN 1 AND 300),
    authors      TEXT[]    NOT NULL DEFAULT '{}',
    year         INTEGER   CHECK (year BETWEEN 0 AND 3000),
    description  TEXT      NOT NULL DEFAULT '' CHECK (length(description) <= 5000),
    url          TEXT      NOT NULL DEFAULT '' CHECK (length(url) <= 2000),
    status       TEXT      NOT NULL DEFAULT 'want'
                 CHECK (status IN ('want', 'reading', 'done', 'dropped')),
    rating       SMALLINT  CHECK (rating BETWEEN 1 AND 5),
    started_on   TEXT,     -- 'YYYY-MM-DD'
    finished_on  TEXT,
    note         TEXT      NOT NULL DEFAULT '' CHECK (length(note) <= 100000),
    current_page INTEGER   CHECK (current_page >= 1),
    page_count   INTEGER   CHECK (page_count >= 1),
    last_read_at TIMESTAMP,
    created_at   TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at   TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE INDEX IF NOT EXISTS idx_library_books_owner ON library_books (owner_id, status, updated_at DESC);

-- PDF и обложки; путь в Storage строит сервис, наружу не отдаётся
CREATE TABLE IF NOT EXISTS library_files (
    id           TEXT      PRIMARY KEY,
    book_id      TEXT      NOT NULL REFERENCES library_books (id) ON DELETE CASCADE,
    owner_id     TEXT      NOT NULL,
    kind         TEXT      NOT NULL CHECK (kind IN ('pdf', 'cover')),
    content_type TEXT      NOT NULL,
    size         BIGINT    NOT NULL,
    storage_key  TEXT      NOT NULL,
    created_at   TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE UNIQUE INDEX IF NOT EXISTS uq_library_files_kind ON library_files (book_id, kind);
CREATE INDEX IF NOT EXISTS idx_library_files_owner ON library_files (owner_id);  -- подсчёт квоты

CREATE TABLE IF NOT EXISTS library_book_shelves (
    book_id  TEXT NOT NULL REFERENCES library_books (id) ON DELETE CASCADE,
    shelf_id TEXT NOT NULL REFERENCES library_shelves (id) ON DELETE CASCADE,
    PRIMARY KEY (book_id, shelf_id)
);

CREATE TABLE IF NOT EXISTS library_page_marks (
    id         TEXT      PRIMARY KEY,
    book_id    TEXT      NOT NULL REFERENCES library_books (id) ON DELETE CASCADE,
    owner_id   TEXT      NOT NULL,
    page       INTEGER   NOT NULL CHECK (page >= 1),
    label      TEXT      NOT NULL DEFAULT '' CHECK (length(label) <= 200),
    created_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE INDEX IF NOT EXISTS idx_library_page_marks_book ON library_page_marks (book_id, page);
```

- Файлы на диске удаляются после коммита удаления строки (книги или
  файла); сбой удаления с диска — в лог, не в ответ. Сироты подчищает
  тот же подход, что у вложений вики.
- Хранилище — существующий `Storage` (`io.ReadSeekCloser`), отдельный
  префикс пути `library/<owner>/<book>/<file id>`.

---

## 4. REST API

`/api/v1/library/...`, через gateway — `/api/nexus/v1/library/...`. Обёртка
`{"data": …}`, ошибки по полям, как у проектов.

Правка gateway не нужна: PDF ограничен 100 МБ — столько уже пропускает
общая локация nexus (`client_max_body_size 100m`), §8.1.

### 4.1. Книги

| Метод и путь | Что делает |
|---|---|
| `GET /library/books?status=&shelf=&q=&sort=` | список карточек без заметки; `q` — по названию и авторам; `sort` = `updated` (по умолчанию) / `title` / `last_read` / `added` |
| `POST /library/books` | создать (все поля §2.1, кроме файла и обложки; `shelf_ids`) |
| `GET /library/books/{id}` | книга целиком: заметка, полки, сведения о файле и обложке |
| `PATCH /library/books/{id}` | частичная правка, включая `shelf_ids` |
| `DELETE /library/books/{id}` | удалить с файлами |
| `PUT /library/books/{id}/progress` | `{current_page}` — маленький частый запрос от читалки |

### 4.2. Файл и обложка

| Метод и путь | Что делает |
|---|---|
| `PUT /library/books/{id}/file` | загрузить или заменить PDF (multipart: `file`, `page_count`) |
| `GET /library/books/{id}/file` | отдать через `http.ServeContent`: `inline`, Range, `ETag`; `?download=1` → `attachment` |
| `DELETE /library/books/{id}/file` | удалить PDF |
| `PUT /library/books/{id}/cover` | загрузить обложку (multipart) |
| `GET /library/books/{id}/cover` | отдать обложку, кеш по `ETag` |
| `DELETE /library/books/{id}/cover` | удалить обложку |
| `GET /library/usage` | `{used, quota}` в байтах |

### 4.3. Полки и закладки

| Метод и путь | Что делает |
|---|---|
| `GET /library/shelves` | полки со счётчиком книг |
| `POST /library/shelves` | создать |
| `PATCH /library/shelves/{id}` | имя, цвет, позиция |
| `DELETE /library/shelves/{id}` | удалить (книги остаются) |
| `GET /library/books/{id}/marks` | закладки страниц |
| `POST /library/books/{id}/marks` | `{page, label}` |
| `PATCH/DELETE /library/books/{id}/marks/{markId}` | править / удалить |

---

## 5. Интерфейс (nexus-service-frontend)

### 5.1. Маршруты и меню

- `/library` — список; `/library/:id` — книга; `/library/:id/read` — читалка
  (полноэкранная, без бокового меню).
- Пункт «Библиотека» в меню рядом с «Заметками» / «Вики».

### 5.2. Список

- Вкладки по статусу: Все / Читаю / Хочу / Прочитано / Брошено.
- Слева (на телефоне — выпадающий список) — полки.
- Сетка обложек; на карточке: обложка или заглушка (инициалы + цвет по
  названию), название, авторы, полоска прогресса для `reading`,
  значки «PDF» / «ссылка». Переключатель на компактный список.
- Сверху блок «Продолжить чтение» — до 3 книг `reading` с PDF по
  `last_read_at`.
- Поиск, сортировка, кнопка «Добавить книгу».

### 5.3. Добавление и страница книги

- Форма: название, авторы, ссылка, PDF (перетаскиванием), полки, статус.
  Брошенный в форму PDF сразу даёт обложку с первой страницы и
  `page_count`; название берётся из метаданных PDF (`Title`/`Author`),
  если поле пустое.
- Страница книги: обложка, поля, кнопки «Читать» / «Продолжить с
  стр. N» / «Открыть ссылку» / «Скачать», заметка, закладки страниц.

### 5.4. Читалка

- `pdfjs-dist`, ленивый чанк (только на `/library/:id/read`), воркер
  из сборки. Документ грузится по Range (`disableAutoFetch`), а не
  целиком.
- Непрерывная прокрутка с виртуализацией страниц, текстовый слой
  (выделение, копирование), поиск по тексту.
- Тулбар: «стр. N из M» с вводом номера, масштаб / «по ширине»,
  оглавление PDF (outline), закладки страниц, полный экран, скачать.
- Открывается на `current_page`; при смене страницы сохраняет прогресс
  (§2.4). На телефоне — по ширине экрана, тулбар скрывается при прокрутке.
- Тёмная тема: опционально инверсия страниц (фильтр), переключатель.

---

## 6. Идеи на следующие этапы

- EPUB (epub.js) с тем же прогрессом в процентах.
- ISBN → метаданные и обложка из Open Library.
- Выделения в тексте → цитаты в заметку книги.
- Цель «N книг в год», статистика по прочитанному.
- Связь с «Проектами» / «Вики»: ссылка на книгу `[[...]]`.

---

## 7. Этапы

| Этап | Содержание | Результат |
|---|---|---|
| 1. Основа | миграция 000010, API книг и полок, файл и обложка с квотой, список, форма, страница книги, «Скачать» | книги можно хранить |
| 2. Читалка | pdf.js: Range, страницы, масштаб, прогресс, «Продолжить чтение», обложка с первой страницы | книги можно читать |
| 3. Удобства | поиск по тексту, оглавление, закладки страниц, тёмный режим страниц | — |

Первая версия = этапы 1–2.

---

## 8. Открытые вопросы

Открытых нет.

### 8.1. Решено (2026-10-28)

Пользователь принял предложения черновика и попросил приступать.

| Вопрос | Решение |
|---|---|
| Автоматика статуса | Да: первое чтение книги из «Хочу прочитать» переводит её в «Читаю» с датой начала; «Прочитано» ставит дату окончания, если её нет |
| Лимиты | 5 ГБ квоты на пользователя. PDF — **100 МБ, а не 300**: столько пропускает общая локация nexus на gateway, и так же ограничен «Диск» (§9) |
| Ссылка у книги | Одна |
| Обложка книги по ссылке | Ручная загрузка или заглушка с названием и автором |

---

## 9. Статус реализации

### Этапы 1–2 и часть этапа 3 — сделаны (2026-10-28)

Проверено вживую: API через curl (nexus-service напрямую), интерфейс — в
headless Chromium на 1280 и 390 px через gateway (dev-стек). Создание книги
с PDF (название и автор из метаданных, обложка из первой страницы), страница
книги, читалка (переход на страницу, текстовый слой, тёмные страницы,
закладки), сохранение прогресса и «Продолжить — стр. N», полки, список с
фильтрами.

- **nexus-service:** миграция `000010_library`, `domain/library`,
  `service/library.go`, `handler/library.go`, `repository/postgres/library.go`,
  `LIBRARY_QUOTA_MB`; API — раздел «Library» в `docs/api.md`.
- **nexus-service-frontend:** `entities/library`, `features/library/*`
  (форма книги, полки, загрузка PDF), `widgets/pdf-reader`, страницы
  `library`, `book`, `book-reader`; pdf.js — `shared/lib/pdf`, данные pdf.js
  (cMaps, шрифты, wasm) — плагин `pdfjsAssets` в `vite.config.ts`.
- **Корень:** `LIBRARY_QUOTA_MB` в `compose-*.yml` и `.env*.example`.
  Правка gateway не понадобилась (100 МБ, §8.1).

Сверх этапов 1–2 сделано из этапа 3: оглавление PDF, закладки страниц,
тёмные страницы. Не сделан поиск по тексту.

### Отличия от §2–§5

- PDF — до 100 МБ (§8.1).
- Обложка — JPEG или PNG до 3 МБ телом запроса, как фото контакта, а не
  multipart и не WebP. Клиент ужимает её до 480 px по ширине.
- У полок нет ручного порядка — список по названию.
- `GET /books/{id}/file` — `no-cache` с ETag (файл можно заменить), обложка —
  `immutable` с `?v=<id>`.
- Читалка тянет PDF кусками по 256 КБ через свой транспорт pdf.js
  (`PDFDataRangeTransport`) и axios-клиент: если сессия истекла посреди
  чтения, клиент обновит её и повторит запрос.
- Воркер pdf.js собирается через `?worker` в `.js`: `.mjs` nginx фронтенда
  может отдать с неверным MIME-типом, и модульный воркер не запустится.
