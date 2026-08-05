# Предпросмотр файлов без скачивания целиком

Спецификация перевода fileshare-превью с «качаем файл в память» на потоковую
отдачу. Затрагивает три компонента: `nexus-service`, nginx-gateway и
`nexus-service-frontend`.

> **Статус: пункты 1–6 реализованы.** Пункт 7 (миниатюры) — отдельная фаза,
> см. §4. Отклонения от текста ниже, принятые при реализации, сведены в §8.

## Проблема

Открытие md/txt/img/pdf в модалке идёт через тот же эндпоинт, что и «Скачать»:

- `nexus-service-frontend/src/entities/fileshares/file/api/fetch-fileshare-blob-api.ts:13` — `GET /files/dl/{token}`, `responseType: "blob"` (img, pdf)
- `nexus-service-frontend/src/entities/fileshares/file/api/fetch-fileshare-text-api.ts:12` — тот же URL, `responseType: "text"` (txt, md)
- `nexus-service-frontend/src/entities/fileshares/file/api/download-fileshare-api.ts:4` — и скачивание туда же

Никаких `Range`, частичного чтения или ограничения по размеру нет — файл целиком
приезжает в память вкладки, потом из него делается object URL в
`store/useFileshareObjectUrlStore.ts:54`.

Побочные эффекты важнее самого трафика. Бэкенд на каждый `GET /files/dl`
инкрементит счётчик **до** отдачи тела (`nexus-service/internal/service/fileshare.go:65`),
и там же перед этим проверяется `IsDownloadable()`. Отсюда:

1. Просмотр накручивает `downloads` — цифра в панели «Скачиваний» врёт.
2. Если у шары стоит `max_downloads`, **просмотр сжигает квоту**. Файл с лимитом
   1 после одного предпросмотра становится недоступен, ничего не скачав.

Хендлер (`nexus-service/internal/handler/fileshare.go:81-95`) всегда шлёт
`Content-Disposition: attachment` и отдаёт `io.Copy` без `http.ServeContent` —
Range не поддерживается в принципе.

Отдельно: `PreviewPanel.tsx` ничего не качает, это статичная панель с иконкой и
метаданными. Качают модалки из `features/fileshare/preview-*`.

## Идея

Один новый публичный эндпоинт `GET /files/preview/{token}`, отдающий контент
через `http.ServeContent` с `inline`-диспозицией и иммутабельным кешем. После
этого весь слой «Blob → object URL» на фронте удаляется: браузер сам решает,
сколько байт ему нужно.

---

## 1. Бэкенд

### 1.1. Storage: нужен Seek

`http.ServeContent` требует `io.ReadSeeker` — без него не будет ни Range, ни 206.
Сейчас интерфейс отдаёт `io.ReadCloser`
(`internal/domain/fileshare/storage.go:10`), хотя реализация уже возвращает
`*os.File` (`internal/repository/storage/local.go:36`), который seek умеет.

```go
type Storage interface {
	Put(ctx context.Context, path string, r io.Reader) error
	// Возвращает io.ReadSeekCloser: предпросмотр отдаётся через
	// http.ServeContent, которому нужен Seek для Range-запросов.
	// Реализация поверх S3 должна эмулировать Seek ранжированными GET.
	Get(ctx context.Context, path string) (io.ReadSeekCloser, error)
	Delete(ctx context.Context, path string) error
}
```

`LocalStorage.Get` меняется только в сигнатуре — тело то же. Не делать type
assertion в хендлере: тип-ассершн молча деградирует, когда появится S3, а
сигнатура — сломает компиляцию, что здесь и нужно.

### 1.2. Домен: белый список превьюабельных типов

Самая важная часть, и её легко пропустить. `inline` + пользовательская загрузка =
**stored XSS**: залил `evil.html` или `payload.svg`, отдал ссылку — скрипт
исполняется на origin API, с доступом к кукам сессии. Отдавать `inline` можно
только известным безопасным типам.

Новый файл `internal/domain/fileshare/preview.go`:

```go
// Типы, которые безопасно отдавать inline. Всё остальное — только
// attachment: HTML и SVG исполняют скрипты на origin API, то есть
// превью произвольной загрузки было бы stored XSS.
var inlineTypes = map[string]bool{
	"image/png": true, "image/jpeg": true, "image/gif": true,
	"image/webp": true, "image/avif": true,
	"application/pdf": true,
	"text/plain":      true,
	"video/mp4": true, "video/webm": true,
	"audio/mpeg": true, "audio/ogg": true, "audio/wav": true,
}

func IsInlineSafe(contentType string) bool {
	base, _, err := mime.ParseMediaType(contentType)
	if err != nil {
		return false
	}
	return inlineTypes[base]
}
```

`image/svg+xml` в списке намеренно нет. Если SVG понадобится — только через
`Content-Security-Policy: sandbox` и отдельным решением.

### 1.3. Сервис: `Preview` рядом с `Download`

```go
func (s *FileShareService) Preview(ctx context.Context, token fileshare.Token) (*fileshare.PreviewResult, error) {
	f, err := s.repo.GetByToken(ctx, token)
	if err != nil {
		return nil, err
	}
	if f.IsExpired() {
		return nil, fileshare.ErrExpired
	}
	// Лимит скачиваний проверяем и здесь: max_downloads ограничивает
	// распространение содержимого, а просмотр — тоже распространение.
	if !f.IsDownloadable() {
		return nil, fileshare.ErrDownloadLimitReached
	}
	if !fileshare.IsInlineSafe(f.ContentType) {
		return nil, fileshare.ErrPreviewUnsupported // → 415
	}

	rs, err := s.storage.Get(ctx, f.StoragePath)
	if err != nil {
		return nil, err
	}
	// IncrementDownloads здесь нет — в этом весь смысл эндпоинта.
	return &fileshare.PreviewResult{
		FileName: f.FileName, ContentType: f.ContentType,
		ModTime: f.CreatedAt, ETag: string(f.Token), Content: rs,
	}, nil
}
```

Отличие от `Download` (`internal/service/fileshare.go:47`) ровно в двух вещах:
нет `IncrementDownloads` и есть проверка типа.

Решение по `max_downloads` спорное — вариант «просмотр не считается и лимит не
проверяет» тоже защитим, но тогда лимит перестаёт что-либо ограничивать, раз
содержимое доступно глазами. Рекомендация — как в коде выше.

### 1.4. Хендлер

```go
func (h *FileShareHandler) Preview(w http.ResponseWriter, r *http.Request) {
	res, err := h.svc.Preview(r.Context(), fileshare.Token(chi.URLParam(r, "token")))
	if err != nil {
		fileshareError(w, err)
		return
	}
	defer res.Content.Close()

	w.Header().Set("Content-Type", res.ContentType)
	// nosniff обязателен: без него браузер может «угадать» text/html
	// в файле, объявленном как text/plain, и исполнить его.
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("Content-Disposition", "inline; "+encodeFilename(res.FileName))
	// Содержимое шары неизменяемо: новый файл — новый токен.
	w.Header().Set("Cache-Control", "private, max-age=31536000, immutable")
	w.Header().Set("ETag", strconv.Quote(res.ETag))

	// Range, 206, If-Range, If-None-Match и Content-Length — на нём.
	http.ServeContent(w, r, res.FileName, res.ModTime, res.Content)
}
```

`Content-Length` руками не ставить — `ServeContent` посчитает сам, и для 206 он
будет другим.

**Попутный баг.** `encodeFilename` нужен и старому `Download` тоже: сейчас там
`fmt.Sprintf("attachment; filename=\"%s\"", ...)`
(`internal/handler/fileshare.go:92`) — имя с кириллицей или кавычкой ломает
заголовок. Правильно, по RFC 5987:

```go
func encodeFilename(name string) string {
	return fmt.Sprintf("filename=%q; filename*=UTF-8''%s",
		strings.NewReplacer(`"`, "", "\\", "", "\n", "", "\r", "").Replace(name),
		url.PathEscape(name))
}
```

На фронте регулярка в `api/download-fileshare-api.ts:12` должна тогда читать
сначала `filename*`, потом падать на `filename`.

### 1.5. Роут

Рядом с публичным `dl` (`internal/router/router.go:33`):

```go
// публичные по токену — без владельца, в этом весь смысл шаринга
r.Get("/dl/{token}", fh.Download)
r.Get("/preview/{token}", fh.Preview)
```

---

## 2. Nginx

Без этого шага анонимный получатель ссылки превью не увидит. В
`docker/nginx/includes/locations/nexus-service.conf` (общий файл для dev и прода)
блок публичного `dl` стоит **до** общего `auth_request`-блока, и порядок
regex-локаций тут значим. Расширяем паттерн:

```nginx
# скачивание и предпросмотр по публичной ссылке — без сессии
location ~ ^/api/nexus(/v1/files/(dl|preview)/.*)$ {
    set $upstream http://nexus-service:8080;
    rewrite ^/api/nexus(/v1/files/(?:dl|preview)/.*)$ /api$1 break;
    proxy_pass $upstream;
    include includes/proxy_headers.conf;

    # зачищаем «доверенные» заголовки — этот путь не проходит auth_request
    proxy_set_header X-User-Id "";
    proxy_set_header X-User-Roles "";

    # для перемотки видео: без этого nginx буферизует ответ целиком
    # и Range-запрос упирается в задержку на весь файл
    proxy_buffering off;
    proxy_http_version 1.1;
}
```

---

## 3. Фронтенд

### 3.1. Что удаляется целиком

- `api/fetch-fileshare-blob-api.ts`
- `store/useFileshareObjectUrlStore.ts` — вместе с ручным `revokeObjectURL`,
  хитростью с `data.slice` для подмены MIME и костылём
  `isSuccess && url === null` из строки 64
- `store/useFileshareImageStore.ts`, `store/useFilesharePdfStore.ts`
- ключи `blobs`/`blob` из `store/useFilesStore.ts:29-30`
- соответствующие строки барреля `entities/fileshares/file/index.ts:49`

Это и есть «чисто»: минус пять файлов и весь ручной учёт памяти. Кешем
занимается браузер, а не TanStack Query.

### 3.2. Что появляется

`src/entities/fileshares/file/lib/getFilesharePreviewUrl.ts`:

```ts
import { envConfig } from "@/shared/config";

/**
 * Ссылка на предпросмотр — чистая строка, без запроса. Эндпоинт публичный
 * (как и скачивание), поэтому куки и refresh-перехватчик не нужны: URL
 * можно ставить прямо в src тега.
 */
export function getFilesharePreviewUrl(token: string): string {
	return `${envConfig.service.nexus}/files/preview/${encodeURIComponent(token)}`;
}
```

Отдельно: раз `/files/dl` и `/files/preview` публичны, проблемы с
401 → refresh на тегах не возникает — этих путей `auth_request` не касается
вовсе. Комментарий в `api/fetch-fileshare-blob-api.ts:8-10` про «другой origin
(gateway)» неверен: `baseURL` — относительный путь `/api/nexus/v1`
(`.env`, `core/http-client/axios-client/api/axios-client-nexus.ts:4`), то есть
тот же origin, что и SPA.

### 3.3. Превью-фичи

**Картинка** — `preview-image/ui/ImagePreviewContent` теряет хук и состояние
загрузки, остаётся зум:

```tsx
<img src={getFilesharePreviewUrl(token)} alt={name} decoding="async"
     onError={() => setFailed(true)} />
```

**PDF** — `preview-pdf/ui/PdfPreviewContent`: `<iframe src={url + "#view=FitH"}>`.
Подмена типа на `application/pdf` больше не нужна — сервер отдаёт настоящий.

**Текст и markdown** — единственное место, где запрос остаётся, но усечённый:

```ts
const PREVIEW_LIMIT = 256 * 1024;

export async function fetchFilesharePreviewTextApi(token: string) {
	const res = await axiosClientNexus.get<string>(`/files/preview/${token}`, {
		responseType: "text",
		headers: { Range: `bytes=0-${PREVIEW_LIMIT - 1}` },
		// 206 — ожидаемый успех, не ошибка
		validateStatus: (s) => s === 200 || s === 206,
	});
	return { text: res.data, truncated: res.status === 206 };
}
```

В UI — плашка «показаны первые 256 КБ, скачайте файл целиком». Обрезать нужно по
границе символа: `bytes=0-N` может разрубить UTF-8 посередине, поэтому
декодировать с `TextDecoder` без `fatal` и отбросить последнюю строку.

**Видео и аудио — новое.** В `pages/fileshare/ui/FilesharePage:131-144` ветка
`vid` уходит из `else` в свою модалку:

```tsx
<video src={getFilesharePreviewUrl(token)} controls preload="metadata" />
```

`preload="metadata"` тянет несколько килобайт заголовка, дальше — только по мере
просмотра.

---

## 4. Картинки: превьюшки (фаза 2)

Range не помогает растру — он декодируется целиком. Пока превью открывается по
клику, это терпимо; но иконки в гриде (`pages/fileshare/ui/FileCard`) вместо
реальных миниатюр — это как раз то, ради чего нужен
`/files/thumb/{token}?w=480`: генерация при загрузке
(`golang.org/x/image/draw`, WebP на выходе), файл рядом с оригиналом в storage,
тот же иммутабельный кеш. Тогда каталог из сотни фотографий стоит сотню по 15 КБ,
а не 300 МБ.

---

## 5. Что честно останется скачиваться целиком

- Картинка в модалке (пока нет п.4) — иначе её нельзя декодировать.
- Кнопка «Скачать» — по назначению, через `/dl`, со счётчиком.
- Zip, doc, exe и прочее без превью — сразу в загрузки, как и сейчас.

---

## 6. Ожидаемый выигрыш по типам

| Тип           | Сейчас                  | После                                  |
| ------------- | ----------------------- | -------------------------------------- |
| Видео / аудио | превью нет вообще       | стрим по Range, перемотка              |
| PDF           | весь файл в память      | постранично встроенным просмотрщиком   |
| Текст / md    | весь файл, вкладка виснет | первые 256 КБ + плашка усечения       |
| Картинки      | Blob + object URL, 5 мин в heap | кеш браузера; целиком — до фазы 4 |
| Все типы      | `downloads++`, жжётся квота | счётчик не трогается               |

---

## 7. Порядок работ

1. ✅ `Storage.Get` → `io.ReadSeekCloser` + белый список типов
2. ✅ `Preview` в сервисе, хендлере, роутере; заодно `encodeFilename` в `Download`
3. ✅ nginx-локация
4. ✅ `getFilesharePreviewUrl`, снос Blob-слоя, перевод img/pdf
5. ✅ Range-текст с плашкой усечения
6. ✅ Видео/аудио модалка
7. ⬜ Миниатюры — фаза 2, см. §4

Пункты 1-4 — один связный коммит, дальше независимо.

---

## 8. Отклонения от плана при реализации

**`ResolveInlineType` вместо `IsInlineSafe`.** Проверка типа по одному
`content_type` уронила бы уже работающий предпросмотр: браузер при загрузке
часто присылает пустой тип или `application/octet-stream` — для `.md` почти
всегда. Функция возвращает не «да/нет», а сам тип: заявленный, если он в белом
списке, иначе восстановленный по расширению — и только до записи из того же
списка. Заявленный `text/html` расширением `.png` не «исправляется», то есть
защита от stored XSS не ослабла. В отдаваемый заголовок идёт результат
функции, а не сырой `content_type` из базы.

**В белом списке дополнительно `text/markdown` и `image/bmp`.** Фронтовые
предикаты `isMarkdownFile`/`isImageFile` считают их превьюабельными; без них
файл открывался бы ошибкой. Оба типа браузер не исполняет.

**`url.QueryEscape` вместо `url.PathEscape` в `encodeFilename`.** PathEscape
оставляет как есть `;`, `,` и `=`, поэтому имя вида `отчёт;май.pdf` обрубило
бы параметр заголовка. QueryEscape кодирует их; пробел из `+` заменяется на
`%20` вручную.

**Усечение определяется по `Content-Range`, а не по статусу 206.**
`http.ServeContent` отвечает 206 на любой валидный `Range` — в том числе когда
диапазон покрывает файл целиком. Признак `truncated: res.status === 206` из
§3.3 показывал бы плашку на каждом текстовом файле.

**Обрезка по границе символа — без `TextDecoder`.** Тело читается через
`responseType: "text"`, то есть уже декодированным: до байтов не добраться, а
обрывок UTF-8 браузер уже заменил на U+FFFD. Отбрасываем последнюю строку —
она всё равно неполная, и битый символ уходит вместе с ней.

**`proxy_http_version 1.1` в nginx-локацию не добавлен** — он уже задан на
уровне `http` и наследуется.

**Плашка усечения — общий `Notice` в `shared/ui-kit/data-display`.** Нужна
двум фичам (`preview-text` и `preview-markdown`), а импорт между слайсами
одного слоя в FSD запрещён.

**Видео и аудио — одна фича `preview-media`**, а не две: разница между ними в
одном теге. В `FileType` добавлен `aud`.
