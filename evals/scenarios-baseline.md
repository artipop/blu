# Eval: scenarios — 2026-10-30T03:13:22Z

5 runs per scenario. Pass = every check of the step passed. Known steps count too.

## Summary

| config | prompt | pass | without known | known | checks failing | provider errors | latency p50 / p90 | tokens in (cached) / out | cost |
|---|---|---|---|---|---|---|---|---|---|
| gpt-6.1-terra | builtin `77083a26` | 89% (67/75) | 91% | 60% | intent ×5, task ×5, has “меня” ×2, has “vite” ×1 | 0 | 2046 / 2875 ms | 120986 (117270) / 4829 | — |

## Changes

- **gpt-6.1-terra · builtin** vs baseline gpt-6.1-terra · builtin `77083a26`: 80% → 89% (+9.3 pp)
  - better: `later-about-sprints#1` «Логарифм, отдельно: покажи карточки на доске спринты 2026» 20% → 100%
  - better: `later-about-sprints#4` «Голубой, покажи карточки по спринтам 2026 года» 20% → 100%
  - better: `vite-and-board-in-parallel#1` «Как там наши задачи двигаются?» 80% → 100%
  - better: `vite-and-board-in-parallel#2` «А пока посмотри, какие карточки есть на доске 2026» 80% → 100%
  - better: `vite-and-board-in-parallel#3` «Это идёт в соседней сессии, параллельно?» 80% → 100%
  - worse: `kaiten-tasks#0` «Логарифм, посмотри, какие задачи есть на мне» 100% → 60%
  - worse: `kaiten-tasks#2` «Те, что на доске спринты 2026» 40% → 0%
- **gpt-6.1-terra · builtin** vs previous run gpt-6.1-terra · builtin `77083a26`: 80% → 89% (+9.3 pp)
  - better: `later-about-sprints#1` «Логарифм, отдельно: покажи карточки на доске спринты 2026» 20% → 100%
  - better: `later-about-sprints#4` «Голубой, покажи карточки по спринтам 2026 года» 20% → 100%
  - better: `vite-and-board-in-parallel#1` «Как там наши задачи двигаются?» 80% → 100%
  - better: `vite-and-board-in-parallel#2` «А пока посмотри, какие карточки есть на доске 2026» 80% → 100%
  - better: `vite-and-board-in-parallel#3` «Это идёт в соседней сессии, параллельно?» 80% → 100%
  - worse: `kaiten-tasks#0` «Логарифм, посмотри, какие задачи есть на мне» 100% → 60%
  - worse: `kaiten-tasks#2` «Те, что на доске спринты 2026» 40% → 0%

## Steps: gpt-6.1-terra · builtin

| step | phrase | pass | failing checks | latency p50 / p90 | cost / step |
|---|---|---|---|---|---|
| `kaiten-tasks#0` | Логарифм, посмотри, какие задачи есть на мне *(known: “на мне” is lost when the wording is cleaned up)* | 60% (3/5) | has “меня” ×2 | 1887 / 2884 ms | — |
| `kaiten-tasks#2` | Те, что на доске спринты 2026 | 0% (0/5) | intent ×5, task ×5 | 2349 / 3424 ms | — |
| `vite-and-board-in-parallel#0` | Логарифм, создай новую задачу в новой сессии и обнови версии вайт | 80% (4/5) | has “vite” ×1 | 2146 / 2477 ms | — |
| `vite-and-board-in-parallel#1` | Как там наши задачи двигаются? | 100% (5/5) | — | 1758 / 2040 ms | — |
| `vite-and-board-in-parallel#2` | А пока посмотри, какие карточки есть на доске 2026 | 100% (5/5) | — | 2126 / 3114 ms | — |
| `vite-and-board-in-parallel#3` | Это идёт в соседней сессии, параллельно? | 100% (5/5) | — | 2424 / 2862 ms | — |
| `later-about-sprints#0` | Логарифм, обнови версии вайт | 100% (5/5) | — | 2283 / 2586 ms | — |
| `later-about-sprints#1` | Логарифм, отдельно: покажи карточки на доске спринты 2026 | 100% (5/5) | — | 2043 / 2148 ms | — |
| `later-about-sprints#4` | Голубой, покажи карточки по спринтам 2026 года | 100% (5/5) | — | 2427 / 6039 ms | — |
| `parallel-smoke#0` | логарифм, создай файл alpha.txt со словом альфа | 100% (5/5) | — | 1888 / 1945 ms | — |
| `parallel-smoke#1` | логарифм, параллельно и отдельно от этого: создай файл beta.txt со словом бета | 100% (5/5) | — | 1733 / 2143 ms | — |
| `english-basics#0` | Cyan, update the Vite version | 100% (5/5) | — | 1941 / 2003 ms | — |
| `english-basics#1` | How is it going? | 100% (5/5) | — | 2020 / 5627 ms | — |
| `english-basics#2` | Leadheat, separately: add a section about running the tests to the README | 100% (5/5) | — | 1737 / 1998 ms | — |
| `english-basics#3` | Blue, cancel that | 100% (5/5) | — | 2215 / 2657 ms | — |

Failures:

- `kaiten-tasks#0`: the task “Посмотри, какие задачи назначены мне.” lacks “меня”
- `kaiten-tasks#2`: intent refine("Посмотри, какие задачи назначены мне на доске «Спринты 2026»."), expected instruct; no task was created; intent refine("Посмотри, какие задачи назначены на меня на доске «Спринты 2026»."), expected instruct
- `vite-and-board-in-parallel#0`: the task “Обнови версии вайт.” lacks “vite”
