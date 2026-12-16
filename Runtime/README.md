# Движок WinBridge для Apple Silicon

WinBridge запускает Windows 11 ARM в QEMU с аппаратной виртуализацией через Hypervisor.framework. Базовый режим использует видеокарту `virtio-ramfb`. Для Direct3D 11 в гостевой Windows нужен драйвер [Triton](https://blog.getutm.app/2026/introducing-triton-directx-11-driver-for-qemu/). Он передаёт команды через Neptune в DXMT, который обращается к Metal на Mac. Устанавливать UTM или D3DMetal не нужно. Ускоренный режим экспериментальный.

## Первая сборка

Нужны Mac с Apple Silicon, графический сеанс macOS, Homebrew в `/opt/homebrew` и настроенный Xcode с компилятором Metal. На тестовом Mac использовались macOS 26.7.3 и Xcode 26.6. Команды выполняйте из корня репозитория.

```bash
brew install swtpm dtc libslirp pixman glib libpng pkgconf ninja cmake python@3.13
xcrun -sdk macosx metal --version
```

Если Xcode сообщает об отсутствии компилятора Metal, установите его командой `xcodebuild -downloadComponent MetalToolchain` и снова проверьте версию. Если Xcode просит завершить первоначальную настройку, откройте Xcode и проверьте условия лицензии. Скрипт не меняет выбор Xcode и не принимает лицензии.

```bash
bash Runtime/build-metal.sh
```

Скрипт загружает архивы QEMU и LLVM с проверкой SHA-256, запрашивает конкретные ревизии Git и ставит инструменты Python в отдельное окружение. Затем он собирает библиотеки графики и QEMU, подготавливает образы UEFI и запускает две проверки. На несколько секунд откроется окно Cocoa. Для этих проверок не нужны ISO, сеть внутри ВМ или установленная Windows.

При успехе появится каталог `~/Library/Application Support/WinBridge/Runtime`. В него входят QEMU, qemu-img, динамические библиотеки, процесс отрисовки и прошивки. Установщик локально подписывает исполняемые файлы и библиотеки, проверяет подписи и задаёт QEMU право `com.apple.security.hypervisor`. Для TPM 2.0 нужен отдельный `/opt/homebrew/bin/swtpm`. Переходите к [подготовке Windows и драйверов](../Provision/README.md).

## Кэш и повторная сборка

Исходники и промежуточные файлы сохраняются в `~/Library/Caches/WinBridge/metal-v1`. Выбирайте собственный доверенный каталог без символических ссылок и без права записи для группы или остальных пользователей. Сборка повторно использует исходники и инструменты из этого каталога. Путь не должен содержать пробелы или двоеточия. При прерывании загрузки можно повторить команду. Для чистой сборки задайте пустой каталог в `WINBRIDGE_BUILD_DIR`. Число параллельных задач задаёт `WINBRIDGE_JOBS`, по умолчанию шесть.

Скрипт сохраняет существующую установку. Для проверки новой версии выберите свободный абсолютный путь и запускайте CLI с тем же значением `WINBRIDGE_RUNTIME`.

```bash
export WINBRIDGE_RUNTIME="$HOME/Library/Caches/WinBridge/NextRuntime"
bash Runtime/build-metal.sh
python3.13 -B Runtime/smoke.py --prefix "$WINBRIDGE_RUNTIME" --metal
```

Чтобы вернуться к обычному пути, выполните `unset WINBRIDGE_RUNTIME`. Кэш можно удалить после проверки, если больше не планируете пересобирать движок, запускать дополнительные тесты или собирать диагностическую версию.

## Что проверять

```bash
python3.13 -B Runtime/test_runtime.py
python3.13 -B Runtime/smoke.py --show
python3.13 -B Runtime/smoke.py --metal
bash Runtime/verify-graphics.sh
```

- `test_runtime.py` проверяет разбор QMP, защиту от ложного результата по стартовой заставке и сохранность существующей установки. Виртуальная машина не запускается.
- `smoke.py` создаёт временное хранилище переменных UEFI и отдельный TPM, проверяет запуск HVF, команды QMP и изменение изображения после загрузки оболочки UEFI. Для ускоренного режима он также проверяет поддержку D3D11 в DXMT на Mac. Ответ выводится в JSON. При нестандартном расположении движка укажите `--prefix`.
- `verify-graphics.sh` требует сохранённый каталог сборки. Скрипт компилирует тесты [Neptune](https://github.com/utmapp/virglrenderer/blob/dd0652b13e589c4c124ea79123a3adcd85173f4f/tests/test_neptune_init.c) и [DXMT](https://github.com/utmapp/dxmt/blob/1fe2e752c98207518a99c9322482f63ebb9f0232/tests/native/README.md) и запускает их с установленными библиотеками. Файлы результатов остаются в отдельной подпапке кэша сборки.

Для проверки плавности нужен отдельный [замер в Windows и окне Mac](../Guest/README.md). Диагностическую версию собирает `python3.13 -B Runtime/build-probe.py "$HOME/Library/Caches/WinBridge/DiagnosticRuntime"`. Она использует уже скомпилированные объекты QEMU, сохраняя штатный исполняемый файл. Замер включается только при `WINBRIDGE_FRAME_PROBE=1`. На пути `egl-unmeasured` частоту доставки кадров на экран определить этим способом нельзя.

### Разделяемые текстуры Direct3D

В [патче DXMT](dxmt-shared-texture.patch) изменена инициализация новых разделяемых текстур в нативной сборке для Mac. Создатель передаёт текстуру другому устройству Direct3D, которое может сразу начать рисовать. Раньше первая отправка команд создателя могла затереть эти пиксели отложенной очисткой или загрузкой исходных данных. Теперь новая область разделяемой памяти уже заполнена нулями, а при наличии исходных данных код копирует строки с учётом шага до передачи дескриптора.

В `verify-graphics.sh` входит [проверка двух устройств](test-shared-texture.cpp). Второе устройство записывает прямоугольник в угол общей текстуры. Первое сверяет его и соседние пиксели при первом чтении. Тест охватывает форматы BGRA и A8, в том числе размеры текстур, которые используются для хранения глифов. Отдельная [проверка панели задач](../Guest/README.md#живая-проверка) работает в запущенной Windows.

### Снимки окна произвольной ширины

При изменении размера окна ширина рабочего стола бывает не кратна четырём. Для `winbridge screen` [патч QEMU](qmp-ppm.patch) записывает в PPM ровно три байта RGB на пиксель. Без него в конце строки остаются байты выравнивания pixman. Для проверки установите ширину, например 1718 пикселей, и запустите [тест трея](../Guest/Tests/tray.py). Он сверяет нижнюю часть кадра QEMU с изображением в Windows.

## Состав и лицензии

Версии подобраны по [списку источников UTM 5.0.9](https://github.com/utmapp/UTM/blob/v5.0.9-2/patches/sources). Полные идентификаторы и команды сборки находятся в [build-metal.sh](build-metal.sh). Для ANGLE и libepoxy изменено расположение загружаемых библиотек. В QEMU включена сборка TCG из-за зависимости GICv3. WinBridge явно указывает `-accel hvf` при запуске.

В базовом окне Cocoa [изменён способ передачи пикселей из QEMU](cocoa-snapshot.patch). Core Graphics может дочитывать изображение после того, как гостевая система переключила видеорежим. Собственная копия кадра или курсора живёт до [вызова releaseData](https://developer.apple.com/documentation/coregraphics/cgdataprovider/init%28datainfo%3Adata%3Asize%3Areleasedata%3A%29). При сборке [отдельный тест](test-snapshot.c) меняет исходные пиксели и проверяет, что отложенное чтение по-прежнему даёт исходный кадр. Для прямого вывода текстур Metal этот шаг копирования кадра не применяется.

| Компонент | Источник и лицензия |
| --- | --- |
| QEMU 10.0.12-utm | [GPL v2 для эмулятора в целом](https://github.com/utmapp/qemu/blob/v10.0.12-utm/LICENSE). Прошивки имеют [собственные условия](https://github.com/utmapp/qemu/blob/v10.0.12-utm/pc-bios/edk2-licenses.txt). |
| ANGLE из WebKit | [BSD-3-Clause](https://github.com/utmapp/WebKit/blob/ed78ab6e1a37f4f11583a0bd038f22ec91f3ff10/Source/ThirdParty/ANGLE/LICENSE) |
| libepoxy и virglrenderer | MIT для [libepoxy](https://github.com/utmapp/libepoxy/blob/bf98587477fe68d07b93319ece7b40a7d0e2eabe/COPYING) и [virglrenderer](https://github.com/utmapp/virglrenderer/blob/dd0652b13e589c4c124ea79123a3adcd85173f4f/COPYING) |
| DXMT | [LGPL 2.1 или позднее](https://github.com/utmapp/dxmt/blob/1fe2e752c98207518a99c9322482f63ebb9f0232/LICENSE) |
| directx-native | Apache 2.0 для ревизий [DXMT](https://github.com/osy/directx-native/blob/7258be1c56cdbf1e55c56b1bc4a866169c8ca0da/LICENSE) и [virglrenderer](https://github.com/osy/directx-native/blob/942bd55dc51c06ec6b905bbf64ebab8e913aed43/LICENSE) |
| LLVM 15.0.7 | [Apache 2.0 с исключениями LLVM](https://github.com/llvm/llvm-project/blob/llvmorg-15.0.7/llvm/LICENSE.TXT) |

Установщик копирует тексты лицензий основных компонентов и доступные файлы лицензий библиотек Homebrew в `share/licenses` внутри Runtime. Этот рецепт предназначен для локальной сборки. Перед распространением готового комплекта отдельно проверьте условия всех включённых компонентов, в том числе требования к предоставлению исходников. Windows, гостевые драйверы и ROBIN поставляются отдельно.

[Ход работ и результаты испытаний](PROGRESS.md)
