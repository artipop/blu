# Eval: scenarios — 2026-10-30T03:58:52Z

5 runs per scenario. Pass = every check of the step passed. Known steps count too. [low–high] is the 95% interval of the pass rate.

## Summary

| config | prompt | pass | without known | known | checks failing | provider errors | latency p50 / p90 | tokens in (cached) / out | cost |
|---|---|---|---|---|---|---|---|---|---|
| gpt-6.1-terra | builtin `c1900e99` | 99% [96–100] (129/130) | 99% | — | has “vite” ×1 | 0 | 1825 / 2330 ms | 214450 (193204) / 7228 | $0.067 |

## Changes

- **gpt-6.1-terra · builtin** vs baseline gpt-6.1-terra · builtin `77083a26`: 98% → 99% (+0.8 pp)
  - better: `later-about-the-sprint#0` «Пебл, обнови версии вайт» 80% → 100%
  - better: `later-about-the-sprint#4` «Голубой, покажи задачи спринта 42 по исполнителям» 80% → 100%
  - worse: `vite-and-sprint-in-parallel#0` «Пебл, создай новую задачу в новой сессии и обнови версии вайт» 100% → 80%
- **gpt-6.1-terra · builtin** vs previous run gpt-6.1-terra · builtin `77083a26`: 98% → 99% (+0.8 pp)
  - better: `later-about-the-sprint#0` «Пебл, обнови версии вайт» 80% → 100%
  - better: `later-about-the-sprint#4` «Голубой, покажи задачи спринта 42 по исполнителям» 80% → 100%
  - worse: `vite-and-sprint-in-parallel#0` «Пебл, создай новую задачу в новой сессии и обнови версии вайт» 100% → 80%

## Steps: gpt-6.1-terra · builtin

| step | phrase | pass | failing checks | latency p50 / p90 | cost / step |
|---|---|---|---|---|---|
| `my-issues#0` | Пебл, посмотри, какие задачи есть на мне | 100% (5/5) | — | 2878 / 3355 ms | $0.00040 |
| `my-issues#2` | Те, что в спринте 42 | 100% (5/5) | — | 1847 / 2139 ms | $0.00073 |
| `my-issues-en#0` | Pebble, check which issues are assigned to me | 100% (5/5) | — | 1679 / 2076 ms | $0.00030 |
| `my-issues-en#2` | The ones in sprint 42 | 100% (5/5) | — | 1957 / 2039 ms | $0.00039 |
| `vite-and-sprint-in-parallel#0` | Пебл, создай новую задачу в новой сессии и обнови версии вайт | 80% (4/5) | has “vite” ×1 | 2187 / 2624 ms | $0.00051 |
| `vite-and-sprint-in-parallel#1` | Как там наши задачи двигаются? | 100% (5/5) | — | 1988 / 2066 ms | $0.00071 |
| `vite-and-sprint-in-parallel#2` | А пока посмотри, какие задачи есть в спринте 42 | 100% (5/5) | — | 1710 / 2145 ms | $0.00070 |
| `vite-and-sprint-in-parallel#3` | Это идёт в соседней сессии, параллельно? | 100% (5/5) | — | 2410 / 2563 ms | $0.00088 |
| `vite-and-sprint-in-parallel-en#0` | Pebble, create a new task in a new session and update the Vite versions | 100% (5/5) | — | 1703 / 1836 ms | $0.00029 |
| `vite-and-sprint-in-parallel-en#1` | How are our tasks coming along? | 100% (5/5) | — | 1798 / 2262 ms | $0.00067 |
| `vite-and-sprint-in-parallel-en#2` | Meanwhile, check which issues are in sprint 42 | 100% (5/5) | — | 1663 / 1854 ms | $0.00064 |
| `vite-and-sprint-in-parallel-en#3` | Is that running in a separate session, in parallel? | 100% (5/5) | — | 2233 / 3076 ms | $0.00081 |
| `later-about-the-sprint#0` | Пебл, обнови версии вайт | 100% (5/5) | — | 2217 / 2635 ms | $0.00052 |
| `later-about-the-sprint#1` | Пебл, отдельно: покажи задачи в спринте 42 | 100% (5/5) | — | 1643 / 1945 ms | $0.00033 |
| `later-about-the-sprint#4` | Голубой, покажи задачи спринта 42 по исполнителям | 100% (5/5) | — | 1842 / 1902 ms | $0.00035 |
| `later-about-the-sprint-en#0` | Pebble, update the Vite versions | 100% (5/5) | — | 1641 / 1869 ms | $0.00029 |
| `later-about-the-sprint-en#1` | Pebble, separately: show the issues in sprint 42 | 100% (5/5) | — | 1721 / 2045 ms | $0.00062 |
| `later-about-the-sprint-en#4` | Cyan, show the sprint 42 issues by assignee | 100% (5/5) | — | 1718 / 1946 ms | $0.00069 |
| `parallel-smoke#0` | пебл, создай файл alpha.txt со словом альфа | 100% (5/5) | — | 1690 / 1847 ms | $0.00035 |
| `parallel-smoke#1` | пебл, параллельно и отдельно от этого: создай файл beta.txt со словом бета | 100% (5/5) | — | 1751 / 1960 ms | $0.00034 |
| `parallel-smoke-en#0` | pebble, create a file alpha.txt with the word alpha | 100% (5/5) | — | 1796 / 2307 ms | $0.00032 |
| `parallel-smoke-en#1` | pebble, in parallel and separately from that: create a file beta.txt with the word beta | 100% (5/5) | — | 1742 / 1886 ms | $0.00033 |
| `english-basics#0` | Cyan, update the Vite version | 100% (5/5) | — | 1691 / 1826 ms | $0.00029 |
| `english-basics#1` | How is it going? | 100% (5/5) | — | 1894 / 2173 ms | $0.00063 |
| `english-basics#2` | Lantern, separately: add a section about running the tests to the README | 100% (5/5) | — | 1784 / 2175 ms | $0.00065 |
| `english-basics#3` | Blue, cancel that | 100% (5/5) | — | 1604 / 2357 ms | $0.00067 |

Failures:

- `vite-and-sprint-in-parallel#0`: the task “Обнови версии вайт.” lacks “vite”
