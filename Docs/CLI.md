# Локальное управление Windows

Примеры для Terminal в macOS и машины `Demo`. Замените имя на значение из `winbridge list`, сохранив регистр. Если CLI установлена, но отсутствует в PATH, выполните `export PATH="$HOME/.local/bin:$PATH"`. Команда `winbridge --help` показывает краткую справку.

## Что нужно агенту

1. Доступ к `winbridge` от имени владельца виртуальной машины на Mac.
2. Для работы с программами нужен [WinBridge Guest](../Guest/README.md) в интерактивном сеансе Windows. Ввод через виртуальные устройства и снимки QMP доступны также в UEFI, установщике и на экране входа.
3. Сеть, RDP и открытые TCP-порты для управления не нужны. Запускайте в одной ВМ по одному сценарию, если он меняет фокус, печатает текст или двигает мышь. Пользователь видит те же окна.

~~~sh
winbridge doctor
winbridge list
winbridge status Demo
# Если машина выключена
winbridge start Demo
# Войдите в Windows
winbridge wait Demo 180
winbridge ping Demo
~~~

`doctor` проверяет доступность движка. Смотрите поля `result.basic.available` и `result.dxmt.available` независимо от кода возврата. Проверка графического драйвера в госте описана [отдельно](Performance.md). `wait` повторяет только `ping` до появления интерактивного сеанса. Время ожидания в секундах, по умолчанию 180. Видимый рабочий стол может появиться раньше гостевого агента.

## Ответы и ошибки

Каждая операция выдаёт в stdout одну строку JSON UTF-8. Код выхода CLI равен 0 при успехе, 1 при ошибке и 2 при ошибке использования. Запрос справки выдаёт обычный текст.

~~~json
{"ok":true,"result":{"architecture":"Arm64","interactive":true,"session":1,"version":1}}
~~~

~~~json
{"ok":false,"error":{"code":"unknown_machine","message":"No machine named Demo."}}
~~~

- `socket_error` с сообщением `Operation not permitted` может означать, что среда выполнения клиента не даёт доступ к локальным Unix-сокетам. Проверьте разрешения среды. Для подключения не нужно открывать сетевой порт или делать каталог общедоступным.
- `busy` означает, что канал занят. Операции QMP и гостевого агента используют разные блокировки. Повторите чтение через небольшой интервал.
- `timeout` или `disconnected` после отправки команды оставляют её результат неопределённым. Перед повтором проверьте, запустилась ли программа, появился ли файл или изменился ли интерфейс.
- `invalid_config` в списке означает ошибку чтения одной машины. Проверьте её каталог и `machine.json`, сохранив диск, TPM и прошивку.
- `guest_update_required` при отправке файла означает, что агенту в Windows нужна поддержка транзакционной передачи. Установите совместимую версию [гостевого агента](../Guest/README.md).

## Запуск приложений и PowerShell

~~~sh
winbridge run Demo 'C:\Windows\System32\notepad.exe'
winbridge run Demo 'C:\Windows\explorer.exe' 'C:\Windows'
winbridge studio Demo
winbridge ps Demo 'Get-Process -Name explorer | Select-Object Id,ProcessName'
winbridge ps Demo - 60000 <<'PS'
$ErrorActionPreference = 'Stop'
Get-CimInstance Win32_VideoController |
    Select-Object Name,DriverVersion,CurrentHorizontalResolution,CurrentVerticalResolution,CurrentRefreshRate |
    ConvertTo-Json -Compress
PS
~~~

`run` принимает абсолютный путь на диске Windows. Аргументы передаются отдельно, без разбора оболочкой. Успешный запуск возвращает PID. Если приложение уже открыто, новый процесс может передать работу существующему. Для проверки готовности используйте `ui wait` или снимок. `studio` находит ROBIN Standalone в профиле текущего пользователя.

`ps` возвращает `result.exitCode`, `result.stdout` и `result.stderr`. Ненулевой код процесса PowerShell возможен даже при `ok: true`. Для ошибок командлетов укажите `$ErrorActionPreference = 'Stop'`. При запуске консольной программы в конце сценария передайте `exit $LASTEXITCODE`. Тайм-аут PowerShell задаётся **в миллисекундах** от 1 до 600000, по умолчанию 30000. Вывод ограничен 4 млн символов на поток. Запускайте долговременные приложения через `run`.

## Файлы

~~~sh
winbridge ps Demo 'New-Item C:\Work -ItemType Directory -Force | Out-Null'
printf '%s\n' 'Проверка' > ./example.txt
winbridge put Demo ./example.txt 'C:\Work\пример.txt'
winbridge get Demo 'C:\Work\пример.txt' ./received.txt
cmp ./example.txt ./received.txt
~~~

`put` отправляет обычный файл блоками до 1 МиБ. Нужен существующий каталог в Windows. Успешная передача заменяет файл назначения. Прежнее содержимое сохраняется до завершения загрузки. Если подтверждение последней операции потерялось, проверьте результат через `get`. Передавать файл, который одновременно меняется, не рекомендуется.

`get` и `screen` на Mac создают **новый** файл с доступом владельцу. При совпадении имени выберите другой путь. Перед резервным копированием данных приложения дождитесь завершения его записи.

## Снимки, мышь и клавиатура

~~~sh
winbridge screen Demo ./before.png
winbridge move Demo 450 320
winbridge click Demo 450 320
winbridge click Demo 120 250 --double
winbridge click Demo 120 250 --right
winbridge drag Demo 200 140 640 360
winbridge scroll Demo 480 400 3
winbridge key Demo ctrl-a
winbridge type Demo 'Отчёт за декабрь'
winbridge key Demo tab enter
winbridge screen Demo ./after.png
~~~

Это независимые примеры. Перед нажатием проверьте положение элементов на снимке. Начало координат — левый верхний пиксель Windows. Размер в пикселях возвращают `width` и `height` из `screen`. Масштаб Retina окна Mac учитывать не нужно. `move` только перемещает указатель. Прокрутка положительна вниз, отрицательна вверх, от 1 до 100 шагов.

`key` принимает имена клавиш QEMU. Дефис соединяет клавиши одновременного нажатия, пробел разделяет последовательные нажатия. Для переключения раскладки Windows удобно `winbridge key Demo win-space`. До входа `winbridge boot-type Demo 'Example123'` вводит ASCII для раскладки US. После входа `type` передаёт Unicode в текущее поле.

Вместо текста, сценария или JSON можно передать `-` и подать UTF-8 на stdin. Завершающий перевод строки при вводе текста тоже передаётся. Проверьте фокус и раскладку перед вводом. Не помещайте пароли в аргументы, журналы и снимки.

## Элементы интерфейса

~~~sh
winbridge ui Demo tree '{"depth":4,"limit":512}'
winbridge ui Demo wait '{"name":"Сохранить","timeoutMs":15000}'
winbridge ui Demo set '{"automationId":"FileName","value":"Отчёт.txt"}'
winbridge ui Demo invoke '{"name":"Сохранить"}'
~~~

Имена и идентификаторы в примере условны. Возьмите точное имя или `automationId` из `nodes[].element`. При указании двух полей должны совпасть оба. Несколько совпадений дают `ambiguous_element`. Проверяйте `processId`, `enabled`, `offscreen`, `bounds` и флаг `truncated` дерева. Если приложение не предоставляет шаблоны Value или Invoke, проверьте экран и используйте мышь. UI Automation действует в обычном интерактивном сеансе.

## Низкоуровневые операции

`rpc` принимает JSON с полями `op` и `args`. CLI сама создаёт и проверяет идентификатор. Полный список полей и ограничений см. в [контракте агента](../Guest/README.md#формат-обмена).

~~~sh
winbridge rpc Demo - <<'JSON'
{"op":"run","args":{"path":"C:\\Windows\\System32\\notepad.exe","workingDirectory":"C:\\Windows","arguments":[]}}
JSON
~~~

Для передачи файлов используйте `put` и `get`. Несколько вызовов CLI `rpc` открывают отдельные соединения. Передача `file.begin` → `file.append` → `file.commit` требует одного соединения.

## Из Python

Пример проверяет ответ CLI и код завершения процесса в Windows. Команды передаются массивом аргументов. Содержимое PowerShell поступает через stdin.

~~~python
import json
import subprocess

def call(*args, data=None):
    proc = subprocess.run(
        ["winbridge", *args], input=data, capture_output=True,
        encoding="utf-8", timeout=210,
    )
    reply = json.loads(proc.stdout)
    if proc.returncode or not reply["ok"]:
        raise RuntimeError(reply["error"]["code"])
    return reply["result"]

call("wait", "Demo", "180")
result = call("ps", "Demo", "-", "30000", data="Get-Date -Format o")
if result["exitCode"]:
    raise RuntimeError(f"PowerShell exit {result['exitCode']}")
print(result["stdout"].strip())
~~~

## Жизненный цикл ВМ

Для новой машины сначала прочитайте [инструкцию по установке](../Provision/README.md). Параметры меняются при выключенной ВМ.

| Задача | Пример |
| --- | --- |
| Создать ВМ | `winbridge create Demo --disk 100 --cpus 6 --memory 12288 --iso ~/Downloads/Windows-ARM64.iso` |
| Подключить CD и выключить сеть | `winbridge configure Demo --tools ~/Downloads/Tools.iso --network off` |
| Запустить с установочным ISO | `winbridge start Demo --install` |
| Извлечь CD из работающей ВМ | `winbridge eject Demo tools` или `winbridge eject Demo installer` |
| Убрать пути к носителям | `winbridge configure Demo --iso - --tools -` |
| Выбрать графику | `winbridge configure Demo --graphics dxmt` или `winbridge configure Demo --graphics basic` |
| Запустить без окна в режиме basic | `winbridge start Demo --headless` |
| Включить NAT | `winbridge configure Demo --network on` |
| Запросить штатное завершение | `winbridge stop Demo` |
| Проверить завершение | `winbridge status Demo` |

Имя содержит 1–40 латинских букв, цифр, дефисов и подчёркиваний, первый символ не может быть дефисом. Допустимы 2–32 vCPU, 4096–131072 МиБ ОЗУ, 64–4096 ГиБ для нового диска. Выбирайте значения с учётом доступных ресурсов Mac.

`stop` просит Windows завершить работу через гостевой сеанс или ACPI. Дождитесь `stopped` перед копированием каталога ВМ. Если Windows ждёт сохранения документов, вернитесь в окно. Аварийное отключение `stop Demo --force` может привести к потере данных.
