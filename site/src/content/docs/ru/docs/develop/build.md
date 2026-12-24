---
title: Сборка из исходников
description: Сборка blu, приложения для разработки и релиза, устройство проекта.
sidebar:
  order: 1
---

## Требования

macOS 27 на Apple Silicon, Xcode 27.

```sh
open blu.xcodeproj    # в первый раз: ⌘B → «Trust & Enable» для макросов пакетов
xcodebuild build -scheme blu -destination 'platform=macOS'    # Debug = «blu dev»
scripts/install.sh    # Release «blu» в /Applications
```

Макросам пакетов (StructuredQueries, Perception, Dependencies) нужно один раз дать разрешение в Xcode; после этого
`xcodebuild` работает без лишних флагов.

## Два приложения, раздельные данные

| Сборка | Приложение | Bundle id | Данные |
|---|---|---|---|
| Debug | **blu dev** | `art.shaburov.blu.dev` | `Application Support/blu.dev` |
| Release | **blu** | `art.shaburov.blu` | `Application Support/blu` |

У каждого свои записи в Связке ключей, defaults и подсистема логов, так что разрабатывать можно рядом с
повседневным приложением, не трогая его данные. `scripts/install.sh` отказывается заменять релизное приложение,
пока у него идут задачи.

## Формат проекта

Проект в JSON-формате Xcode (`blu.xcodeproj/project.xcproj`). `blu/` и `bluTests/` — синхронизируемые папки: новый
файл попадает в таргет без правки проекта. Схемы и тест-планы остаются классическими файлами.

## Язык

Исходный язык кода, документации, промптов и интерфейса — английский. Строки интерфейса лежат в String Catalog
`blu/Localizable.xcstrings`; русский — первая локализация. Новый текст интерфейса пишите по-английски и добавляйте
перевод в каталог.
