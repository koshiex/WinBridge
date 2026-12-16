# Сборка и проверка

Команды выполняются из корня репозитория на Mac с Apple Silicon.

## 1. Два набора инструментов Apple

[Упаковщик](../../../Scripts/build_app.py) и [обёртка Swift Testing](../../../Tests/run.sh) следуют выбору `DEVELOPER_DIR` или `xcode-select`. Успешная сборка CLI не гарантирует сборку SwiftUI. На SDK 27.2 отдельные Command Line Tools со Swift 6.4.2 могут сообщить `plugin for module 'SwiftUIMacros' not found` при обработке `@State`. Воспроизводите ошибку на простом `View` с `@State`, затем укажите полную Xcode для этой команды. Для [графического движка](../../../Runtime/build-metal.sh) дополнительно нужен Metal Toolchain.

~~~sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer python3 Scripts/build_app.py
env DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun -sdk macosx metal --version
~~~

[Обёртка тестов Swift](../../../Tests/run.sh) добавляет пути фреймворка Testing и библиотеки совместимости при сборке отдельными Command Line Tools. Без `WINBRIDGE_TEST_TRANSFERS=1` пропускаются группы восстановления и передачи файлов. Для полного набора нужен доступ к именованным Unix-сокетам в закрытом временном каталоге.

~~~sh
WINBRIDGE_TEST_TRANSFERS=1 sh Tests/run.sh -c release
python3.13 -B Tests/cli.py .build/release/winbridge -v
~~~

## 2. Исходники для диагностического движка

[build-probe.py](../../../Runtime/build-probe.py) использует исходную команду компиляции Cocoa и команду линковки из Ninja. Для этого нужен полный рабочий каталог сборки с `src` и `build-qemu-tcg`. Каталог установленного Runtime содержит только результат. После смены версии QEMU сверьте имя объекта Cocoa и цель линковки с правилами Ninja.

~~~sh
build_dir="$HOME/Library/Caches/WinBridge/metal-v1"
ninja -C "$build_dir/build-qemu-tcg" -t commands qemu-system-aarch64-unsigned | grep -F 'libcommon.a.p/ui_cocoa.m.o'
python3.13 -B Runtime/build-probe.py --build-dir "$build_dir" "$HOME/Library/Caches/WinBridge/DiagnosticRuntime"
~~~

При нестандартном месте сборки подставьте фактический каталог в `build_dir`. Для результата нужен новый путь. Условия измерения описаны в [методике](../../../Docs/Performance.md).

## 3. Сверка гостевого пакета из Git

В сборке [WinBridge.Guest](../../../Guest/WinBridge.Guest.csproj) .NET SDK добавляет идентификатор коммита к `AssemblyInformationalVersion`. Сборка того же кода до первого коммита и из чистого клона может различаться по EXE и DLL. Сверьте сгенерированный `WinBridge.Guest.AssemblyInfo.cs` под `Guest/obj/Release` и версии пакетов. Для сравнения с копией без идентификатора ревизии выполните отдельную сборку.

~~~sh
out="$(mktemp -d)"
dotnet publish Guest/WinBridge.Guest.csproj -c Release -r win-arm64 \
  --self-contained -p:IncludeSourceRevisionInInformationalVersion=false -o "$out"
shasum -a 256 "$out/WinBridge.Guest.dll"
~~~

Сравнивайте весь каталог публикации при одинаковых версиях SDK и зависимостей. При проверке установки с ISO учитывайте атрибут ReadOnly. [Установщик Windows](../../../Provision/setup.cmd) снимает его при копировании с CD через `robocopy /COPY:DAT /A-:R`, иначе последующая замена библиотеки может завершиться отказом в доступе.

## 4. Как локализовать потерю рисунка в общей текстуре

[Графические тесты](../../../Runtime/verify-graphics.sh) можно выполнить без запуска Windows. Чтобы сравнить две сборки с совместимым ABI, оставьте один и тот же каталог исходников и объектов `WINBRIDGE_BUILD_DIR` и меняйте только `WINBRIDGE_RUNTIME`. Пример для установленного движка и [отдельно собранной версии](../../../Runtime/README.md) при стандартном расположении кэша сборки.

~~~sh
WINBRIDGE_RUNTIME="$HOME/Library/Application Support/WinBridge/Runtime" bash Runtime/verify-graphics.sh
WINBRIDGE_RUNTIME="$HOME/Library/Caches/WinBridge/NextRuntime" bash Runtime/verify-graphics.sh
~~~

В [тесте двух устройств](../../../Runtime/test-shared-texture.cpp) счётчики относятся к трём чтениям одной текстуры. Складывать их нельзя, одна итерация может дать несколько несовпадений.

| Счётчик | Где сравниваются пиксели |
| --- | --- |
| `bad-initial` | Второе устройство сразу после открытия текстуры, до записи |
| `bad-update` | Второе устройство после записи прямоугольника, включая проверку неизменённого фона |
| `lost` | Создатель при первом чтении после завершения записи вторым устройством |

Если `bad-initial=0` и `bad-update=0`, а `lost` положителен, второе устройство уже прочитало правильный рисунок. Проверьте [отложенную инициализацию у создателя](../docs/architecture/graphics.md#5-первое-чтение-общей-текстуры). При ненулевом `bad-initial` сначала проверьте исходные данные и шаг строк. При сбое этой проверки скрипт завершается до запуска общего набора DXMT.
