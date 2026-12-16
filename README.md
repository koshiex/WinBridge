# WinBridge

**Windows 11 ARM в окне macOS и локальная командная строка для работы в той же Windows.** Для Mac с Apple Silicon. Приложение на SwiftUI управляет виртуальными машинами. Запускать программы, передавать файлы, читать элементы интерфейса и управлять мышью можно из терминала, даже когда у Windows отключена сеть.

[Установка Windows](Provision/README.md) · [Справочник CLI](Docs/CLI.md) · [ROBIN Studio](Docs/ROBIN.md) · [Замеры плавности](Docs/Performance.md) · [Журнал разработки](PROGRESS.md)

<img src="Docs/WinBridge.png" width="650" alt="Карточка работающей машины WinBridge с настройками процессора, памяти, графики и меню запуска приложений">

## Что работает

- Создание машины из ISO, настройка CPU, памяти, сети и графики, запуск и штатное выключение. Каждой машине соответствуют свои диск, UEFI и TPM 2.0.
- Аппаратная виртуализация ARM64 через Hypervisor.framework. Устанавливать UTM не требуется. WinBridge собирает QEMU и открытые компоненты графики из исходников.
- Базовый дисплей для установки и восстановления. Экспериментальный Direct3D 11 через Triton, Neptune, DXMT и Metal для работы после установки драйвера.
- Команды JSON для агентов. До входа в Windows доступны снимки и ввод через QMP. После входа добавляются PowerShell, запуск программ, файлы, Unicode и Windows UI Automation.

На M4 Pro в тесте движения окна при 1920×1080 на стороне Metal зафиксировали **105–108 разных кадров/с**. В ROBIN Studio Standalone 2.28.1 Legacy дважды выполнили три этапа тестового робота. Это результаты одного стенда. Тест движения не измеряет частоту кадров в Studio. Сопоставимых замеров старой ВМ UTM нет.

## Установка из исходников

Первая версия рассчитана на локальную сборку. Для приложения нужны macOS 14 или новее, Swift 5.10 или новее с поддержкой SwiftUI и Python 3.9 или новее. Для сборки приложения рекомендуем Xcode, поскольку в отдельных версиях Command Line Tools отсутствуют макросы SwiftUI.

Графический движок проверен на M4 Pro с macOS 26.7.3 и 27.2.1. Для его сборки нужны настроенный Xcode с Metal Toolchain, Homebrew в `/opt/homebrew` и доступ к исходникам зависимостей. Для подготовки гостевого агента потребуется .NET SDK 10. Рекомендуется отдельная тестовая Windows с резервной копией важных данных.

### 1. Соберите приложение и CLI

~~~sh
git clone https://github.com/koshiex/WinBridge.git
cd WinBridge
python3 Scripts/build_app.py --install
export PATH="$HOME/.local/bin:$PATH"
winbridge --help
~~~

Скрипт установит `~/Applications/WinBridge.app` и `~/.local/bin/winbridge`. Профиль оболочки останется прежним. [Как устроены подпись и обновление приложения](Scripts/README.md).

### 2. Соберите движок один раз

Если `winbridge doctor` уже показывает `available: true` для обоих режимов, переходите к следующему шагу. Для первой сборки выполните команды в каталоге проекта.

~~~sh
brew install swtpm dtc libslirp pixman glib libpng pkgconf ninja cmake python@3.13 cdrtools
xcrun -sdk macosx metal --version
bash Runtime/build-metal.sh
winbridge doctor
~~~

Сборка включает LLVM, ANGLE и QEMU. Оставьте время и место для исходников и промежуточных файлов. При повторной сборке скрипт защищает существующий Runtime от замены. [Зависимости, настройка Metal и отдельный каталог сборки](Runtime/README.md).

### 3. Создайте Windows

Скачайте [Windows 11 Arm64 у Microsoft](https://www.microsoft.com/software-download/windows11arm64). Выполните [инструкцию по созданию машины и второго CD](Provision/README.md). Второй CD нужен для установки агента и драйверов. Начните с графики `basic`. Для ускорения после установки Windows сделайте копию выключенной ВМ и выполните [шаги для DXMT](Provision/README.md#экспериментальная-графика).

Если оба носителя уже готовы, откройте приложение и выберите «Новая машина». Назначьте установочный ISO и дополнительный CD. Ресурсы можно изменить до запуска.

~~~sh
open "$HOME/Applications/WinBridge.app"
~~~

## Первые команды в установленной Windows

Пример для выключенной машины `Demo`. После запуска войдите в Windows. Команда `wait` ждёт интерактивный сеанс с работающим агентом.

~~~sh
winbridge list
winbridge start Demo
winbridge wait Demo 180
winbridge run Demo 'C:\Windows\System32\notepad.exe'
winbridge ps Demo 'Get-Date -Format o'
winbridge screen Demo ./desktop.png
winbridge ui Demo tree '{"depth":2,"limit":80}'
~~~

Если установлен ROBIN Standalone, используйте `winbridge studio Demo` или «Запустить программу → ROBIN Studio». Сохраните документы перед выключением. `winbridge stop Demo` отправляет запрос, `winbridge status Demo` позволяет дождаться `stopped`.

## Доступ и ограничения

Управление идёт через локальные Unix-сокеты и virtio-serial. WinBridge не публикует управляющие порты в сети. Любой процесс Mac с доступом к сокетам может управлять ВМ, в том числе через клавиатуру и мышь до входа в систему. Доверяйте агенту как пользователю этой Windows. Для недоверенного кода используйте отдельную машину без чувствительных файлов.

- Нужна отдельная Windows ARM64. Совместимость x86 и x64 зависит от Windows и конкретного приложения. Драйверы Windows должны подходить для ARM64.
- DXMT требует видимое графическое окно. DirectX 12 в этой сборке отключён. Проверка ограничена рабочими приложениями и одной версией ROBIN. При проблемах выключите ВМ и верните `basic`.
- Состояние хранится в `~/Library/Application Support/WinBridge`. Для переноса копируйте **весь каталог выключенной машины**, включая TPM и переменные UEFI. Снимки экрана, логи, диски и установочные CD могут содержать личные данные.

## Материалы проекта

| Задача | Где смотреть |
| --- | --- |
| Собрать и обновить WinBridge.app | [Упаковка приложения](Scripts/README.md) |
| Собрать движок и проверить Metal | [Runtime](Runtime/README.md) |
| Подготовить ISO и драйверы | [Provision](Provision/README.md) |
| Подключить агента | [CLI с примерами](Docs/CLI.md) и [протокол Windows](Guest/README.md) |
| Проверить изменения | [Тесты](Tests/README.md) и [методика замеров](Docs/Performance.md) |
| Разобрать особенности реализации | [База знаний разработчика](ai/knowledge-base/INDEX.md) |
| Посмотреть ход разработки | [План](PLAN.md) и [журнал](PROGRESS.md) |

Собственный код WinBridge распространяется по [MIT](LICENSE). У QEMU, графических библиотек, прошивок и драйверов [свои лицензии](Runtime/README.md#состав-и-лицензии). Windows, ROBIN, ключи, роботы, двоичные сборки и образы ВМ в репозиторий не входят.
