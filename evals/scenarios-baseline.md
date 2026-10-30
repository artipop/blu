# Eval: scenarios — 2026-10-30T03:35:10Z

10 runs per scenario. Pass = every check of the step passed. Known steps count too. [low–high] is the 95% interval of the pass rate.

## Summary

| config | prompt | pass | without known | known | checks failing | provider errors | latency p50 / p90 | tokens in (cached) / out | cost |
|---|---|---|---|---|---|---|---|---|---|
| gpt-6.1-terra | builtin `77083a26` | 99% [95–100] (148/150) | 99% | — | has “vite” ×2 | 0 | 1903 / 2593 ms | 242270 (238508) / 9851 | $0.065 |

## Changes

- **gpt-6.1-terra · builtin** vs baseline gpt-6.1-terra · builtin `77083a26`: 89% → 99% (+9.3 pp)
  - better: `kaiten-tasks#2` «Те, что на доске спринты 2026» 0% → 100%
  - better: `kaiten-tasks#0` «Логарифм, посмотри, какие задачи есть на мне» 60% → 100%
- **gpt-6.1-terra · builtin** vs previous run gpt-6.1-terra · builtin `77083a26`: 89% → 99% (+9.3 pp)
  - better: `kaiten-tasks#2` «Те, что на доске спринты 2026» 0% → 100%
  - better: `kaiten-tasks#0` «Логарифм, посмотри, какие задачи есть на мне» 60% → 100%

## Steps: gpt-6.1-terra · builtin

| step | phrase | pass | failing checks | latency p50 / p90 | cost / step |
|---|---|---|---|---|---|
| `kaiten-tasks#0` | Логарифм, посмотри, какие задачи есть на мне | 100% (10/10) | — | 2001 / 3046 ms | $0.00037 |
| `kaiten-tasks#2` | Те, что на доске спринты 2026 | 100% (10/10) | — | 2322 / 2982 ms | $0.00085 |
| `vite-and-board-in-parallel#0` | Логарифм, создай новую задачу в новой сессии и обнови версии вайт | 80% (8/10) | has “vite” ×2 | 2120 / 2886 ms | $0.00050 |
| `vite-and-board-in-parallel#1` | Как там наши задачи двигаются? | 100% (10/10) | — | 1745 / 2042 ms | $0.00033 |
| `vite-and-board-in-parallel#2` | А пока посмотри, какие карточки есть на доске 2026 | 100% (10/10) | — | 1836 / 1883 ms | $0.00038 |
| `vite-and-board-in-parallel#3` | Это идёт в соседней сессии, параллельно? | 100% (10/10) | — | 2416 / 2921 ms | $0.00060 |
| `later-about-sprints#0` | Логарифм, обнови версии вайт | 100% (10/10) | — | 2358 / 2793 ms | $0.00055 |
| `later-about-sprints#1` | Логарифм, отдельно: покажи карточки на доске спринты 2026 | 100% (10/10) | — | 1771 / 2218 ms | $0.00038 |
| `later-about-sprints#4` | Голубой, покажи карточки по спринтам 2026 года | 100% (10/10) | — | 2098 / 2198 ms | $0.00048 |
| `parallel-smoke#0` | логарифм, создай файл alpha.txt со словом альфа | 100% (10/10) | — | 1692 / 1799 ms | $0.00033 |
| `parallel-smoke#1` | логарифм, параллельно и отдельно от этого: создай файл beta.txt со словом бета | 100% (10/10) | — | 1683 / 1869 ms | $0.00034 |
| `english-basics#0` | Cyan, update the Vite version | 100% (10/10) | — | 1623 / 1798 ms | $0.00029 |
| `english-basics#1` | How is it going? | 100% (10/10) | — | 1833 / 2200 ms | $0.00038 |
| `english-basics#2` | Leadheat, separately: add a section about running the tests to the README | 100% (10/10) | — | 1746 / 2162 ms | $0.00033 |
| `english-basics#3` | Blue, cancel that | 100% (10/10) | — | 1896 / 2404 ms | $0.00039 |

Failures:

- `vite-and-board-in-parallel#0`: the task “Обнови версии вайт.” lacks “vite”
