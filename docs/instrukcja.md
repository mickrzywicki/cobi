# Instrukcja pracy z `cobi`

Jeden feature to jeden agent: prywatny klon repo, osobny kontener coi i Claude w auto mode.
Agent commituje u siebie. Ty przeglądasz jego pracę, przejmujesz ją i **sam robisz commit i push**.

## Jednorazowo

Instalacja krok po kroku jest w [README](../README.md#install). Na końcu `cobi doctor` powie `ready` albo poda, co poprawić, z jedną linią `sudo apt install` dla wszystkich brakujących
pakietów. Linie `opt` są opcjonalne i mówią, co tracisz bez nich (np. `git-delta`: czytelny diff).

Projekty muszą leżeć bezpośrednio w `~/workspace/<projekt>` (inny katalog: `COBI_PROJECTS`) i mieć `origin`.

### Wersje języków (opcjonalnie, raz na projekt)

```bash
cd ~/workspace/proj && cobi build     # raz; potem cobi new i start same przebudowują, gdy trzeba
```

Buduje obraz `cobi-proj`: `coi-default` plus shellcheck plus wersje, które `origin/main` deklaruje w `.tool-versions`,
`mise.toml` (jego `[tools]`), `.ruby-version`, `.node-version`, `.nvmrc`, `.python-version`, `.go-version`,
`.java-version` i linii `go` z `go.mod`, instalowane przez mise. Używają go agenci i senior tego projektu; inne
projekty zostają na `coi-default`. Gdy obraz ma Go projektu, Twoje Go nie jest montowane.

Gdy projekt ma obraz, cobi pilnuje, żeby był aktualny: po zmianie tych wersji (albo `coi/build.sh`) `cobi new` i
`cobi start` najpierw go przebudowują (kilka minut), a gdy budowanie się nie uda, zatrzymują się. `cobi doctor` w
projekcie mówi to samo bez budowania. Projekt, w którym nie było `cobi build`, nigdy nie jest budowany sam. Po
przebudowie `coi-default` uruchom `cobi build` sam: tego nic nie zauważy.

- Do budowania trafiają tylko wersje. cobi czyta te pliki (`lib/versions.py`, parserem TOML z Pythona, więc `cobi build`
  wymaga Pythona 3.11+ na Twoim komputerze) i pisze nowe, w których są same nazwy narzędzi i wersje. Komentarze i inne
  tabele `mise.toml` (`[env]`, `[tasks]`, ...) są pomijane. Wszystko inne w `[tools]` lub `.tool-versions` zatrzymuje
  budowanie: opcje albo tabela narzędzia, szablon, prefiks backendu (`npm:`, `cargo:`, `asdf:<url>`). Pozostałe pliki
  mają jedną wersję, `.python-version` po jednej w wierszu.
- Zależności instaluje agent, przez allowlistę sieci. Nazwy, które rejestr mise rozwiązuje do pakietu (`prettier`), nie
  trafiają do obrazu.
- Budowanie ma otwartą sieć. Niektóre języki (`php`) to wtyczki mise, które uruchamiają tam własne skrypty.
- Z kilku wersji jednego narzędzia pierwsza na liście jest domyślnym `node`, `python3` itd.; pozostałe są pod
  własnymi nazwami (`python3.12`).
- Programy doinstalowane później przez `pip`, `gem` albo `npm -g` nie są w PATH agenta: `python -m`, `bundle exec`,
  `npx`.

**Dlaczego skrypt budowania działa jako root:** `coi build` uruchamia go jako root w jednorazowym kontenerze
budowania, bo instalacja pakietów systemowych (apt) wymaga tam roota. To nie jest root na Twoim komputerze: kontenery coi
są nieuprzywilejowane, więc root w środku to na hoście zwykłe, nieużywane id użytkownika (idmap Incusa, osobny dla
każdego kontenera). Jako root cobi uruchamia tylko budowanie: agent, senior i tester działają jako `code`, który nie ma
sudo (patrz [Limity i ustawienia bezpieczeństwa](#limity-i-ustawienia-bezpieczeństwa)). Granicą jest kontener. Jako
root działają tylko stałe kroki cobi (apt, katalog z plikami wersji, linki w `/usr/local/bin`); `mise install` z wersjami projektu działa jako `code`, po tym jak `lib/versions.py` je przepisał. Co
budowanie naprawdę wnosi: pobiera z internetu (pakiety Ubuntu, wersje języków z ich zwykłych źródeł), a to, co
zainstaluje, trafia do każdego kontenera agenta i seniora tego projektu, więc ufaj temu tak, jak na własnym komputerze. W
kontenerze budowania nie ma niczego Twojego: kluczy ani tokenów, a z repo tylko nazwy narzędzi i wersje.

### Allowlista sieci

Każdy kontener ma domeny z `coi/config.toml` (Anthropic, npm, PyPI, Go). Projekt dostaje też rejestry pakietów według
manifestów w katalogu głównym `origin/main`, z tabeli [coi/registries](../coi/registries): `Gemfile` dodaje
rubygems.org, `Cargo.toml` crates.io i tak dalej. `cobi new` i `cobi start` wypisują, co doszło; senior ma tę samą
listę. Domeny pochodzą tylko z tabeli, nigdy z plików projektu (prywatny rejestr z `Gemfile` nie zostanie dodany).
Nowy język dopisujesz w tabeli: nazwa pliku, potem domeny. Każda domena to też droga na zewnątrz dla danych.

### Limity i ustawienia bezpieczeństwa

Każdy kontener ma najwyżej 8 GiB pamięci (powyżej jądro zabija proces w kontenerze) i 2000 procesów (`[limits]` w
`coi/config.toml`), więc jeden agent nie zajmie całego komputera.

Agent nie może zostać rootem: nie ma sudo ani Dockera (jego gniazdo dawałoby roota), a wywołania jądra, przez które
często ucieka się z kontenera (io_uring, bpf, userfaultfd, keyringi), są zablokowane. To sekcja `[security]` w
`coi/config.toml`, więc obowiązuje w każdym kontenerze, który cobi uruchamia: agenta, seniora i testera. Pakiety są
tylko z obrazu (`cobi build`); projekt, którego testy potrzebują Dockera albo sudo, nie uruchomi ich w kontenerze.

## Układ pracy w tmux

```bash
cobi tmux        # poza tmux: otwiera (albo wznawia) sesję agentów
```

Agenci mają **osobny serwer tmux** (`tmux -L cobi`) z wyglądem z `tmux/tmux.conf`, a Twój zwykły tmux zostaje nietknięty.
Przy pierwszym uruchomieniu skrypt pobiera wtyczki tmux-sensible i tmux-yank do `state/tmux/`, przypięte do sprawdzonych commitów.

- Okno **1** to `cobi-tui` ([opis niżej](#tui)): taski, ich ekran na żywo, powiadomienia z dźwiękiem i start seniora. Gdy go nie da się zbudować (brak Go albo błąd budowania), `cobi tmux` mówi dlaczego jedną linią i otwiera okno 1 po staremu, jako `watch`.
- Stary `watch` (okno 1 bez TUI, albo wpisany ręcznie): ponumerowana tabela wszystkich agentów (z nazwą kontenera i numerem okna) oraz powiadomienia z dźwiękiem.
  - `o`: otwiera okno działającego agenta, który okna nie ma (np. po zamknięciu go albo po restarcie tmux), albo przechodzi do jego okna.
  - `s`: uruchamia agenta od nowa w nowym oknie (`cobi start`). Pyta, czy kontynuować ostatnią rozmowę. Na stan `○ agent gone`, `○ exited` i `○ stopped`.
  - `k`: ubicie kontenera wybranego tasku (pyta o numer i o potwierdzenie). Klon zostaje, więc `cobi start <id>` uruchomi go od nowa.
  - `r`: usunięcie tasku razem z kontenerem i klonem, jak `cobi rm`. Jeśli agent ma nieprzejęte commity, `rm` odmówi, a `watch` osobno zapyta, czy je porzucić (`--force`).
  - `q`: wyjście z `watch`.
- Pod tabelą starego `watch` jest **log audytu wszystkich tasków** (`cobi audit`): zdarzenia bezpieczeństwa coi, jedna linia na zdarzenie, `czas  projekt/task  poziom  opis`. Przy ostrzeżeniach i alarmach pod spodem są liczby od coi (np. ile MB zapisu) i procesy agenta działające w tej chwili, także w tle (`↳ running: uv sync --frozen`): podejrzani, bo coi nie mówi, który to był. Ten sam alarm z tymi samymi podejrzanymi pokazuje się najwyżej raz na minutę, z liczbą pominiętych powtórzeń; nowi podejrzani od razu. coi tylko alarmuje, nie zamraża kontenera. Nowe taski dołączają same.
- Kolejne okna to taski: każdy działający task ma okno `projekt/id` z samym agentem. Gdy kontener zniknie (np. `k` w watch), okno zamyka się samo.
- Nowy task uruchamiasz w oknie z powłoką (`Ctrl-b c`, potem `cd` do projektu i `cobi new <id>`). Task otwiera swoje okno w tej samej sesji.

Pasek na dole:

```
 ✻ cobi  agents │  ▸1 watch   2 proj/t1 ●   3 proj/t2     5h 42% ↻2h13m · 7d 18% │ ✻ claude agent │ 14:45
 └─ gdzie jesteś  └─ okna: ▸ bieżące, ● agent coś wypisał  └─ limity Claude           └─ co działa w panelu │ godzina
```

- Lewa plakietka zmienia się w białe `✻ PREFIX`, gdy wciśniesz `Ctrl-b`, czyli tmux czeka na drugi klawisz.
- **Limity Claude** (całe konto): `5h` to okno 5-godzinne z czasem do resetu (`↻`), a `7d` to limit tygodniowy. Kolor pomarańczowy oznacza ≥70%, czerwony ≥90%. Dane podaje linia statusu agentów (`box/statusline`), więc odświeżają się, gdy któryś agent pracuje. Starsze niż 10 minut mają dopisek `(Nm ago)`, a po minięciu resetu okna 5h widać `5h reset`. Twoje sesje Claude poza kontenerami też zużywają limit, ale pasek zobaczy to dopiero przy następnym odczycie agenta.
- Po prawej widać, co działa w bieżącym panelu: `claude agent` albo program i katalog, np. `zsh in ~/workspace/proj`.
- Okna można też klikać myszą.

| Skrót | Działanie |
|---|---|
| `Ctrl-b w` | lista okien z podglądem (najwygodniejsze przy wielu taskach) |
| `Ctrl-b <numer>` | przejście do okna o tym numerze |
| `Ctrl-b n` / `Ctrl-b p` | następne / poprzednie okno |
| `Ctrl-b c` | nowe okno |
| `Ctrl-b z` | powiększenie bieżącego panelu (np. tabeli watch bez logu audytu) i powrót |
| `Ctrl-b d` | odłączenie od tmux, wszystko działa dalej w tle (wracasz przez `cobi tmux`) |

### Dwa poziomy tmux

- **Twój tmux** (powyżej) ma okna z agentami. Uruchamiaj w nim wszystko.
- **tmux w kontenerze**: tam trafiasz przez `cobi attach <id>`. Ma jedno okno, z Claude, i skróty z tabeli tam nie działają. Wychodzisz przez `Ctrl-b d`, a gdy jesteś zagnieżdżony w swoim tmux, przez `Ctrl-b Ctrl-b d`.
  Zamiast `attach` lepiej przełączać okna w swoim tmux.

Wyjście z Claude (`/exit`) kończy sesję agenta i zostawia w oknie powłokę kontenera. `cobi start <id>` sam ją zamyka i uruchamia
agenta od nowa na tym samym klonie. Z `--resume` agent pamięta dotychczasową rozmowę, a konfigurację cobi dostaje aktualną.

## TUI

`cobi-tui` to bogatszy ekran z tymi samymi taskami. Pokazuje tylko to, co mówią komendy cobi ([czego oczekuje](tui-contract.md), po angielsku), i uruchamia komendy cobi;
okna obsługuje przez tmux.
`cobi tmux` uruchamia go jako okno 1 zamiast `cobi watch` i `cobi audit`. Sam buduje `bin/cobi-tui`, gdy go nie ma albo jest starszy
niż `cmd/cobi-tui/*.go`, `go.mod` i `go.sum` (Go 1.27.5 lub nowsze, z `COBI_GOROOT`, z mise albo z `PATH`; bez pobierania toolchaina).
Bez Go albo gdy budowanie się nie uda, mówi dlaczego jedną linią i otwiera stare panele `watch` + `audit`: cobi działa bez Go.

TUI nie wysyła powiadomień i nie uruchamia seniora. Dlatego okno 1 uruchamia też bez ekranu sprawdzenia z `cobi watch`
(`cobi watch --tui`), dokładnie raz: kończą się razem z tym oknem. Gdy wyjdziesz z TUI, okno się zamyka, a `cobi tmux` je przywraca. Błędy tych sprawdzeń trafiają do `state/watch-checks.log`.
Wpisany ręcznie `cobi watch` pokazuje prostą tabelę tasków, odświeżaną co 5 s, z tymi samymi sprawdzeniami: bez klawiszy, resztę robisz komendami. Ręcznie (wtedy bez powiadomień):

```bash
cd ~/cobi && go build -o bin/cobi-tui ./cmd/cobi-tui
bin/cobi-tui          # używa `cobi` z PATH albo $COBI_BIN
```

Pokazuje limity Claude, listę tasków, zdarzenia bezpieczeństwa coi (`high` i `critical` otwierają okienko) oraz dla
wybranego taska jedną z trzech zakładek: **live** (ekran agenta na żywo, z werdyktem reviewera), **activity** (oś czasu
jego wywołań narzędzi) i **senior** (log ostatniego przeglądu seniora, odświeżany co 2 s). Linie szersze niż panel są
zawijane, nie obcinane; gdy ekran robi się przez to wyższy niż panel, widać jego koniec (`enter` otwiera całe okno).

**Lista tasków.** Każdy task ma tyle wierszy, ile potrzebuje, a długie wartości są zawijane, nie obcinane: id, projekt,
stan (czas od ostatniego sygnału, aktywność z ostatnich 15 minut, numer okna), gałąź oraz werdykt reviewera z licznikami.
`◇ senior due` znaczy, że przegląd seniora czeka na start, `◆ senior running`, że trwa. Gdy lista jest wyższa niż panel,
przewija się całymi taskami i wybrany zawsze widać.

**Zakładka senior przełącza się sama.** Gdy rusza przegląd wybranego taska, panel przechodzi na `senior`, a 5 sekund po
jego końcu wraca na `live`. Nie wraca, jeśli w międzyczasie zmieniłeś zakładkę albo task. Przegląd innego taska niczego
nie przełącza. Panel tmux obok agenta działa jak dotąd.

**Zasoby.** Pod ekranem live jedna linia pokazuje, ile zużywa kontener taska, według `cobi top --json` co 5 sekund (zawsze jedno odczytanie naraz; gdy coi jest wolne albo zawodzi, liczby po 20 s po prostu znikają, bez komunikatów o błędach): `cpu 140% ▁▃▇█▆  mem 2.1G/8G  disk r 3 w 40 MB/s  net 0.1 MB/s`. Wykres to ostatnie 20 odczytów CPU (100% to jeden rdzeń; przy większym zużyciu skala rośnie). W wąskim panelu prawy koniec linii jest pomijany. Lista tasków pokazuje `cpu 140% 2.1G` w linii stanu każdego taska. Zamrożony task ma `■ frozen` (`frozen by you`, gdy zrobiło to `p`).

Task bezczynny, którego reviewer nie powiedział „Ship” (agent skończył po rundach review, a werdykt został otwarty), ma
we wpisie na liście i w panelu `⚠ reviewer did not agree · v runs the senior`: testy i senior nie ruszyły, a to Ty
decydujesz, czy je uruchomić.

Wynik testera jest w linii stanu taska: `tests ✓`, `tests ✗` albo `testing`; panel podaje commit (`tests: pass @ a1b2c3d`).

W prawym górnym rogu tego panelu jest licznik `review N · senior M · tester K`: ile razy w sumie dla tego taska
uruchomił się reviewer, senior i tester (w wąskim oknie `r3 s1 t2`, a gdy brak miejsca, licznika nie ma). Te same liczniki ma wpis każdego taska.

| Klawisz | Działanie |
|---|---|
| `↑` `↓` | wybór taska |
| `tab` | zakładki: live, activity, senior |
| `enter` | przejście do okna taska w tmux cobi |
| `o` | otwiera okno działającego agenta, który go nie ma |
| `m` | wiadomość do agenta, `ctrl+s` wysyła |
| `s` | uruchamia agenta od nowa, pyta, czy kontynuować rozmowę |
| `d` | `cobi diff` w `less`, w kolorach; w delcie, gdy jest zainstalowana |
| `t` | `cobi top`: procesy w kontenerze taska, od najbardziej obciążających, w `less` |
| `x` | `cobi test`: testy projektu na commitach taska, w `less`; wynik widać też na liście (`tests ✓` zielony, `tests ✗` czerwony, `testing`) |
| `v` | `cobi senior`: przegląd seniora na commitach taska teraz (najpierw pyta: zużywa limity Claude i wysyła uwagi do agenta). Działa w tle: TUI zostaje używalne, także inne klawisze tego taska, a wyjście z TUI go nie przerywa. Odmowa, gdy przegląd albo testy taska trwają. Przebieg, który się wysypie, wysyła powiadomienie |
| `p` | zamraża kontener taska albo go wznawia, gdy jest zamrożony (najpierw pyta). Przy wznawianiu taska zamrożonego przez monitoring coi ostrzega, żeby najpierw zajrzeć do panelu audit |
| `u` | sync: agent dostaje najnowszy `origin/main` do scalenia (`cobi sync`), najpierw pyta |
| `k`, `r` | ubicie kontenera, usunięcie taska; oba najpierw pytają |
| `?`, `q` | pomoc, wyjście |

## Cykl pracy nad jednym feature

```bash
cd ~/workspace/proj
cobi test --show                   # 0. raz na projekt: polecenie testów zgadnięte przez cobi; inne: cobi test --set '...'
cobi new login-fix                 # 1. klon z origin/main na ai/login-fix, Claude startuje w nowym oknie
                                   # 2. w oknie agenta wpisujesz zadanie (albo: cobi say login-fix "...")
                                   #    dalej samo: reviewer → testy na świeżym klonie → senior; uwagi i czerwone testy
                                   #    wracają do agenta. Powiadomienie, gdy gotowe albo czeka na Twoją decyzję
cobi diff login-fix                # 3. przegląd commitów agenta + ostrzeżenia o ryzykownych plikach
git switch -c feature/login-fix    # 4. Twoja gałąź (apply nie działa na main/master)
cobi try login-fix bin/test        #    testy u Ciebie, jeszcze bez akceptacji; potem sam wraca na Twoją gałąź
cobi apply login-fix               # 5. zmiany agenta trafiają do staged, bez commita
git diff --cached                  # 6. ostatni przegląd
git commit                         # 7. edytor otwiera się z propozycją opisu od agenta: popraw, zapisz. Push też robisz Ty
git push -u origin feature/login-fix
cobi rm login-fix                  # 8. sprzątanie (odmówi, jeśli coś nie zostało przejęte)
```

- **Wiele tasków naraz?** Dopóki działa `cobi watch` (okno z TUI), cobi sprawdza każdy task względem Twojego `origin/main`
  i względem pozostałych tasków projektu i wcześnie ostrzega, które pliki by się pokłóciły: kolumna `CONFLICTS` w
  `cobi ls` (`main:3 x-task:1`) i czerwone `⚠ main 3 · x-task 1` w TUI, a nazwy plików w panelu live. Czyta tylko kopię
  commitów agentów w Twoim repo i sam nigdy nie robi `fetch` z `origin`: `main` jest tak świeży jak Twój ostatni `git fetch`,
  `cobi sync` albo `cobi new`. Bez powiadomienia, tylko znaczniki.
- **`apply` zgłasza konflikty?** Twoje pliki zostają bez zmian. cobi przekazuje agentowi Twoją gałąź: on ją scala i
  rozwiązuje konflikty (gdy agent nie działa, cobi najpierw go uruchamia w tmuksie agentów) i mówi Ci o tym; gdy skończy,
  `cobi apply login-fix` przechodzi czysto. Reviewer i testy działają na tym merge'u jak zwykle, senior nie (jeśli
  wcześniej przepuścił już pracę agenta, a Ty od tamtej pory o nic nowego nie prosiłeś), dopóki nie napiszesz do agenta. Samemu: `--here`, a po poprawkach `--resolved`. Gdy konflikty są tylko w plikach Markdown, agent
  scala bez testów i review.
- **`main` poszedł do przodu?** `cobi sync login-fix` (albo `u` w TUI) daje agentowi najnowszy `origin/main` do scalenia,
  tak samo. Nic nie synchronizuje się samo.
- **Dalsza praca w tym samym tasku?** Znowu `cobi say`. Przy następnym `diff` i `apply` widać tylko nowe commity.

**Propozycja commit message.** Po review agent pisze opis całej gałęzi w stylu historii projektu i pokazuje go w podsumowaniu.
`cobi apply` wypisuje go i podstawia do `git commit`. To zawsze jeden opis całej gałęzi (`.task/commit-msg`): agent
aktualizuje go po każdej zmianie, także po scaleniu, zamiast dopisywać drugi. Dopiero gdy go nie ma, propozycją są opisy
nowych commitów agenta.
Nie podoba się? `git commit -m "..."` ją pomija. Żeby przerwać commit w edytorze, usuń cały tekst i zapisz: samo zamknięcie edytora zatwierdzi propozycję.

## Modele i automatyczne review

```
Ty → polecenie → Sonnet 5.5 (high) pracuje i commituje
                   ↓ bramka review (raz na Twoje polecenie)
                 reviewer: /ponytail:ponytail-review ──uwagi──→ Sonnet poprawia (max 3 rundy)
                   ↓ "Verdict: Ship"
                 tester: testy projektu na świeżym klonie (świeży kontener), na tym samym commicie
                   ├─ czerwone → wynik trafia do agenta (max 2 razy), bez seniora → reviewer → tester
                   └─ zielone (albo brak polecenia testów)
                 Senior Dev: świeży kontener + świeży klon, Opus 5.5 (high), claude -p (testy już przeszły: nie uruchamia ich)
                   ├─ CHANGES → uwagi trafiają do agenta jak `cobi say` → reviewer → tester → senior (max 2 razy,
                   │            potem raz samo sprawdzenie odpowiedzi na uwagi)
                   └─ LGTM    → powiadomienie „✓ … is ready” → Twoje `cobi diff`
```

- **Wykonawca:** Sonnet 5.5 na wysokim wysiłku (`box/claude-settings.json`). Zadania w tle i lekkie rzeczy Claude Code sam kieruje do Haiku.
- **Reviewer** (subagent w kontenerze agenta, Opus 5.5 na średnim wysiłku, `box/agents.json`, świeży kontekst, tylko czyta): uruchamia `/ponytail:ponytail-review` (wtyczka `box/ponytail-plugin`: skill z ponytail, bez jego hooków) i ocenia zmiany od ostatniego review. Słowa agenta („testy zielone”, „znany problem”) traktuje jak niesprawdzone, sam uruchamia lintery i testy zmienionej części i wypisuje je w `Checks run:`. Liczy się tylko zwykłe `Verdict: Ship`, nie „Ship after fixing 1”. Werdykt zapisuje hook `SubagentStop` w `.task/verdict.json` razem z commitem, którego dotyczy.
- **Bramka** (hook Stop, `box/review-gate`) zatrzymuje agenta najwyżej raz na Twoje polecenie i każe mu commitować, odpalić reviewera, poprawiać do skutku (max 3 rundy). Raporty subagentów się nie liczą, a subagenci działają na pierwszym planie (`CLAUDE_CODE_DISABLE_BACKGROUND_TASKS=1`). Tura bez zmian w kodzie przechodzi bez review.
- **Senior Dev** (`cobi senior <id>`, automatycznie z `watch`): host robi świeży klon gałęzi agenta z Twojego repo (bez uruchamiania gita w klonie agenta) i odpala w nowym kontenerze jeden przebieg `claude -p` (Opus 5.5, high) z `box/senior-prompt.md`. Senior najpierw wchodzi w tryb `/ponytail:ponytail` (leniwy senior dev, poziom full), potem patrzy na **całą gałąź** od `main`: ponytail-review plus ocena całości (czy pasuje do repo, czy czegoś brakuje, czy testy przechodzą z czystego checkoutu). Agent nie może go ani pominąć, ani ustawić, bo uruchamia go host.
  - `watch` odpala go, gdy agent jest `idle`, a reviewer powiedział „Ship” na commicie, którego senior jeszcze nie widział. W tym czasie stan tasku to `senior`, a na pasku tmux widać `◆ senior`.
  - Na czas review obok agenta otwiera się panel z podglądem pracy seniora, a 30 sekund po werdykcie sam się zamyka (albo od razu po kliknięciu w niego lub klawiszu). Służy tylko do patrzenia. Pełny raport: `senior.md`, zapis kroków: `senior.jsonl` w katalogu tasku.
  - Uwagi seniora (`SENIOR VERDICT: CHANGES`) zawsze trafiają do agenta, bez wołania Ciebie. Na jedno Twoje polecenie przypadają najwyżej 2 przeglądy seniora. Uwagi z drugiego agent też poprawia, a senior uruchamia się jeszcze raz tylko po to, żeby sprawdzić, czy każda uwaga ma odpowiedź i czy poprawki niczego nie zepsuły (`box/senior-check.md`). Jeśli nadal ma uwagi, nie idą już do agenta: dostajesz „needs your decision”. TUI pokazuje ostatnie słowo seniora z commitem (`senior: LGTM @ a1b2c3d` albo `senior: has notes @ ...`). Twoja nowa wiadomość do agenta zaczyna liczenie od nowa. Łącznie automatycznych przeglądów jest najwyżej 6 na task, bo agent mógłby podrobić „nową wiadomość” i palić Twoje limity; potem tylko ręcznie: `cobi senior <id>`.
  - Automatyczny przegląd, który zatrzymał się, zanim zaczął przeglądać (fetch, klon, merge-base), nie jest powtarzany dla tego commita: dostajesz powiadomienie „the senior review could not start” i uruchamiasz `cobi senior <id>` ręcznie.
  - Dostajesz **jedno powiadomienie na końcu**: „is ready” (następny krok: `cobi diff`, `cobi try`) albo „needs your decision” (agent zostawił otwarte uwagi i wyjaśnia je w ostatniej wiadomości; odpowiadasz mu tam).
  - Ręczne `cobi senior <id>` zawsze uruchamia przegląd i zawsze odsyła uwagi (licznik rund liczy od nowa).
- Gdy rusza senior, nie dostajesz zwykłego „done”. Bez „Ship” od reviewera, gdy agent skończył rundy review, dostajesz
  „the reviewer did not agree” (głośno, nie spokojnym dźwiękiem): testy i senior nie ruszyły, przeczytaj ostatnią
  wiadomość agenta i zdecyduj, czy `v` w TUI albo `cobi senior <id>` ma uruchomić seniora mimo to. Nie dostajesz tego, gdy
  agent tylko odpowiedział na pytanie (brak werdyktu po Twojej ostatniej wiadomości) ani gdy po tym werdykcie skończył się
  przegląd seniora (ten uruchomiony ręcznie liczy się wtedy). Tę samą regułę ma `ls --json` jako `not_agreed`. Bez
  „Ship” seniora nikt nie uruchamia sam: to Twoja decyzja.

- **Tester** (`cobi test <id>`, automatycznie z `watch`, po „Ship” reviewera, **przed** seniorem): host robi świeży klon gałęzi agenta z Twojego repo (jak senior: bez gita w klonie agenta, z kontrolą `.coi/`) i uruchamia w nowym kontenerze `coi run -w <klon> -- bash -c '<polecenie>'`: bez Claude, ta sama lista dozwolonych domen, ten sam obraz i limity co u agenta; Go jest w `PATH` jak u agenta.
  - **Polecenie** ustawiasz raz w projekcie: `cobi test --set 'make check'` (zapis w `state/`, nigdy w repo; `--set ''` kasuje, `--show` pokazuje). Bez tego cobi zgaduje z plików w `origin/main` (nigdy z gałęzi agenta), w tej kolejności: wykonywalny `test.sh`, `Makefile` z celem `test:`, `package.json` z `scripts.test` (`npm ci && npm test` przy `package-lock.json`, inaczej `npm install && npm test`), `go.mod` (`go test ./...`). Mówi, co wybrał. Gdy nic nie znajdzie, mówi, jak ustawić polecenie, a wynik to `no command`.
  - **Czas:** najwyżej 10 minut. Kończy to coi (`max_duration`, kod 124), a `timeout` na hoście minutę później jest zabezpieczeniem. Wynik: `timeout`. Kod 124 przed limitem (własny `timeout` projektu) to `fail`.
  - **Przerwany przebieg** (wyłączony komputer, zabity kontener, awaria coi) nie jest wynikiem: liczy się tylko przebieg, w którym polecenie testów samo się skończyło. Automatyczny przebieg powtarza się wtedy raz dla tego commita, a po drugim przerwaniu dostajesz „the tests could not run”, a senior i `apply` czekają na wynik (`cobi test <id>`); `apply` przepuści też `--force`.
  - **Te same narzędzia co CI.** Kontenery to Ubuntu 26.04. Gdy CI projektu działa na innym systemie albo ma inne wersje (shellcheck, lintery, kompilatory), zielony wynik tutaj może być czerwony tam: używaj tych samych wersji.
  - **Wynik** (`pass`, `fail`, `timeout`, `no command`, commit, czas, kod wyjścia) jest w `test-result` w katalogu tasku, wyjście w `test.log`; widać go w `cobi ls` i `ls --json` (`test`, `test_sha`, `tester_runs`). Wyjście to tekst agenta (jego testy je drukują): gdy jest pokazywane albo wysyłane, usuwane są znaki sterujące i zostaje ostatnie 80 linii po najwyżej 200 znaków.
  - **Kiedy samo:** z `watch`, po „Ship” reviewera na commicie, którego nikt nie testował, gdy agent jest `idle`: raz na commit, nie dla commita, który senior już przejrzał, nigdy obok przeglądu seniora tego tasku i najwyżej 6 razy na task (potem senior idzie bez testera). Stan `senior` w `cobi ls` i w TUI obejmuje też testy (w TUI `tests running`). Senior na nie czeka: `pass` albo brak polecenia (`no command`) wpuszcza go dla tego commita, `fail` i `timeout` nie.
  - **Zielone:** rusza senior, a jego polecenie mówi, że host uruchomił `<polecenie>` na dokładnie tym commicie i testy przeszły, więc ma ich nie powtarzać (bez uruchomienia testera dalej każe je uruchomić). Gdy senior nie może ruszyć (wyczerpane rundy), dostajesz zwykłe „done”. **Czerwone** (`fail`, `timeout`): agent dostaje wiadomość `Tests (from cobi): ...` z poleceniem i oczyszczonym końcem wyjścia, poprawia i commituje; jego bramka i reviewer działają od nowa, potem znów testy, potem senior. Najwyżej 2 takie wiadomości na jedną Twoją; potem tylko powiadomienie dla Ciebie i brak seniora dla tego commita. `box/review-gate` traktuje tę wiadomość jak uwagi seniora, nie jak nowe polecenie. Ręczne `cobi test <id>` tylko wypisuje i zapisuje wynik. Porażka trafia do agenta tylko wtedy, gdy jej commit to nadal ostatni „Ship” reviewera i nic od Ciebie nie przyszło; inaczej dostajesz tylko powiadomienie. Przebieg, który zatrzymał się przed startem testów (fetch, klon, merge-base), nie jest powtarzany dla tego commita: dostajesz powiadomienie „tests could not run”, a senior nie jest wstrzymywany.

To kontrola jakości, nie zabezpieczenie: Twój przegląd przez `cobi diff` zostaje obowiązkowy.

**`.coi/` w klonie agenta.** coi czyta `.coi/` z katalogu roboczego jako konfigurację projektu i część ustawień (obraz, limity, monitoring) stosuje bez `coi trust`. Dlatego `cobi start` i senior odmawiają, gdy `.coi/` różni się od tego z `main` w miejscu, od którego wychodzi praca agenta (gdy projekt nie ma `.coi/`, każde jest odrzucane). Przy `start` wystarczy przywrócić albo usunąć wskazany katalog; o odmowie seniora dostajesz powiadomienie „no senior review, .coi changed”. `cobi diff` i `apply` oznaczają `.coi/` jako ryzykowne.

## Testowanie u siebie przed akceptacją

```bash
cobi try login-fix bin/test        # kod agenta w Twoim repo, testy, powrót na Twoją gałąź
cobi try login-fix                 # bez komendy: klikasz i uruchamiasz, co chcesz (też w innych terminalach),
                                   # Enter kończy i wraca na Twoją gałąź
```

- **Repo jest na kodzie agenta tylko wtedy, gdy `try` działa.** Nie twórz wtedy gałęzi: miałaby w sobie commity agenta. Gdyby tak się stało, `cobi apply` odmówi i wypisze komendy naprawcze.
- Zamknięty terminal (np. wylogowanie, żeby przetestować rozszerzenie GNOME) zostawia repo na kodzie agenta. Po teście wróć przez `git switch <gałąź>`.
- Commity agenta mają autora `cobi agent`. Twoje nazwisko w `git log` oznacza commit zrobiony przez Ciebie.
- **Niczego nie akceptujesz.** Nic nie trafia do staged, a `cobi diff` dalej pokazuje całą pracę jako nieprzejętą.
- Testujesz w swoim zwykłym katalogu, więc masz swój `.env`, zależności i bazę. Przed `try` drzewo musi być czyste.
- Gdy komenda się nie powiedzie, cobi pyta, czy wysłać agentowi koniec wyniku (150 linii). Sprawdź, czy nie ma tam sekretów.
- Gdy agent poprawi, powtarzasz tę samą komendę: `try` bierze jego najnowszy commit.
- Problem zauważony ręcznie opisujesz przez `cobi say login-fix "..."`.
- **Kod agenta działa wtedy na Twoim komputerze, poza kontenerem.** Najpierw przejrzyj `cobi diff`. Przy zmianach w ryzykownych plikach (skrypty, Makefile, pliki uruchamiane same przez narzędzia, np. `conftest.py`, `setup.py`, `pyproject.toml`) `try` pyta przed uruchomieniem komendy.

## Poprawki (review → agent → apply)

Zasada: **przeglądasz na `diff`, a `apply` oznacza akceptację**. Dopóki praca agenta Ci się nie podoba, nie przejmuj jej, tylko odsyłaj uwagi.

```bash
cobi diff login-fix                     # 1. co agent zrobił od ostatniego apply
cobi say login-fix "dodaj test na pusty login"   # 2a. krótka uwaga
cobi say login-fix < review.md          # 2b. dłuższe uwagi z pliku: trafiają jako JEDNA wiadomość
                                        #     (watch zawoła Cię, gdy agent skończy)
cobi diff login-fix                     # 3. tylko nowe commity agenta
cobi apply login-fix                    # 4. akceptacja: zmiany w staged
git commit -m "..." && git push         # 5. Ty
```

`review.md` piszesz gdziekolwiek u siebie (np. `/tmp/review.md`). Uwagi z PR na GitHubie po prostu wklejasz do tego pliku z linkiem do linii. `say` niczego nie zapisuje w klonie agenta, tylko wkleja tekst w jego okno.

### Twoje własne poprawki

Możesz po `apply` sam poprawić kod i zacommitować. Kolejne `apply` przenosi tylko nowe commity agenta i **scala je trójstronnie (3-way)** z Twoimi zmianami, więc drobne poprawki obok siebie się nie gryzą. Agent nie widzi Twoich poprawek, więc jeśli są ważne dla dalszej pracy, napisz mu o nich przez `say`.

### Konflikt przy `apply`

Gdy Ty i agent zmieniliście te same linie, `apply` najpierw sprawdza to na kopii indeksu (to samo `git apply --3way`, które zrobiłby naprawdę). Przy konflikcie **nic nie zmienia**: ani plików, ani indeksu, ani zakładki „przejęte”. Wypisuje pliki i od razu robi to, co `--agent` (zwykły `apply` nie wymaga żadnej flagi), a Ty możesz też zrobić to sam:

- `cobi apply <id> --agent` (to samo robi zwykły `apply` z konfliktem): Twoja bieżąca gałąź (same commity, bez niezacommitowanych zmian) idzie do agenta jako paczka `cobi-branch.bundle`, tak samo jak przy `sync`. Agent scala ją ze swoją pracą i rozwiązuje konflikty. Gdy skończy, `cobi apply <id>` przechodzi czysto. Gdy agent nie działa, cobi uruchamia go sam (jak `cobi start <id> --resume`, w oknie tmuksa agentów), czeka, aż Claude ruszy (do 90 s), i dopiero wtedy wysyła wiadomość; jeśli nie ruszy, paczka i tak leży w klonie, a cobi mówi, co uruchomić. Zamrożonego kontenera nie uruchamia: najpierw `cobi unfreeze <id>`. To samo dotyczy `cobi sync`.
- Przy konfliktach w kodzie, w pracy, którą senior już przepuścił (LGTM) i o którą od tamtej pory nic nowego nie prosiłeś, reviewer i testy działają na tym merge'u jak zwykle, **senior nie** (cobi zapisuje to w katalogu tasku, w `merge-only`). Wraca, gdy napiszesz do agenta nową wiadomość albo po udanym `apply`; `cobi senior <id>` ręcznie działa zawsze. Po zielonych testach dostajesz zwykłe powiadomienie. Praca, której senior jeszcze nie widział, zachowuje jego review (razem z merge'em). Konflikty tylko w plikach `*.md` zostają jak były: bez testów i bez reviewera.
- `cobi apply <id> --here`: dawne zachowanie. Znaczniki konfliktu (`<<<<<<<`) trafiają do Twoich plików i zmiany **nie** są uznane za przejęte. Rezygnacja: `git reset --hard` (wracasz do stanu sprzed `apply`, które wymaga czystego drzewa, więc nic swojego nie tracisz). Rozwiązanie: popraw pliki, `git add`, potem `cobi apply <id> --resolved`.

`--resolved` odmawia, dopóki w plikach (także dodanych przez `git add`) zostały nierozwiązane ścieżki albo same znaczniki konfliktu, i wymienia pliki. `git add` kasuje stan „unmerged”, więc znaczniki sprawdzane są w treści. Cobi nie instaluje w Twoim repo żadnego hooka.
- `cobi rm` odmówi, dopóki taki konflikt nie zostanie rozwiązany (albo dasz `--force`).

### Wczesne ostrzeżenie o konfliktach

Przy wielu taskach naraz nie chcesz dowiadywać się o konflikcie dopiero przy `apply`. Gdy działa `cobi watch` (okno 1 w `cobi tmux`), jego sprawdzenia liczą dla każdego tasku, bez udziału agenta, `git merge-tree --write-tree --name-only` w Twoim repo, na kopii commitów agenta (`refs/task/<projekt>/<id>/watch`, własny ref sprawdzeń, żeby nie ruszać `agent`, który czytają senior, tester i `apply`; nigdy git w jego klonie):

- task kontra `refs/remotes/origin/main`: pliki, które by się pokłóciły,
- task kontra każdy inny task tego samego projektu: to samo.

Wynik leży w katalogu tasku (`conflicts`, poza klonem) razem z kluczem z sha, od których zależy (`conflicts.key`): liczy się od nowa tylko wtedy, gdy któreś z nich się zmieniło. Gałąź agenta jest pobierana najwyżej raz na minutę, nie w każdej rundzie co 5 s. **cobi sam nie robi `git fetch origin`**: ostrzeżenie idzie za tym, co Ty pobrałeś albo co pobrały `cobi sync` i `cobi new`. Nazwy plików pochodzą od agenta: bez znaków sterujących, najwyżej 120 znaków, 30 plików na listę i 10 innych tasków.

Gdzie to widać: kolumna `CONFLICTS` w `cobi ls` (`main:3 x-task:1`, `-` gdy nic), w `cobi ls --json` pole `conflicts` (`{"main": [...], "tasks": [{"id": ..., "files": [...]}]}`, `null`, dopóki nic nie policzono), w `cobi-tui` czerwone `⚠ main 3 · x-task 1` we wpisie tasku i nazwy plików w panelu live. Powiadomienia na pulpit nie ma, tylko znaczniki.

### Gdy `main` się przesunie

- Aktualizujesz **swoją** gałąź feature sam (`git rebase origin/main` albo merge). Agent dalej pracuje na starej bazie, a kolejne `apply` scalą się na Twojej gałęzi.
- Agent może scalić `main` sam: `cobi sync <id>`. Jeśli Twoja gałąź ma już ten `origin/main` (zrobiłeś merge albo rebase na niego), `apply` bierze od agenta tylko jego pracę, a nie zmiany z `main` drugi raz, więc nie ma fałszywych konfliktów. Gdy Twoja gałąź go nie ma, zmiany z `main` przychodzą razem z pracą, jak przy merge.
- Jeśli agent naprawdę potrzebuje nowego kodu z `main`: przejmij wszystko (`apply`), `cobi rm`, potem `cobi new` od świeżego `main`. Kontenery są tanie.
- Host celowo nigdy nie wpycha niczego do klonu agenta: `git push` do klonu uruchomiłby na hoście jego (zatrutą) konfigurację.

## Kilka tasków naraz

- Każdy task ma osobny klon, osobną gałąź `ai/<id>`, osobny kontener i osobne okno.
- `cobi ls`, `cobi watch` i `cobi-tui` pokazują wszystkie taski ze wszystkich projektów. Stany: `working` pracuje, `needs_input` czeka na zgodę, `idle` skończył, `senior` review seniora należy się albo trwa, `stale` długo milczy, `frozen` zamrożony przez coi, `exited` Claude wyszedł, `gone` kontener wstał po restarcie komputera bez agenta, `stopped` brak kontenera.
- Po zamknięciu terminala albo restarcie `cobi tmux` wraca do sesji agentów i otwiera okno dla każdego działającego tasku, a okno 1 (TUI, a bez Go `watch` z logiem audytu) odtwarza, jeśli go nie ma. Taski bez kontenera uruchamiasz przez `cobi start <id>`.
- `apply` z dwóch tasków na tę samą gałąź może trafić na konflikt. Postępujesz wtedy jak w sekcji „Konflikt przy `apply`”.

## Komendy

| Komenda | Gdzie | Działanie |
|---|---|---|
| `cobi new <id> [gałąź]` | projekt | nowy klon i kontener, Claude startuje |
| `cobi start <id> [--resume]` | projekt | ponowne uruchomienie agenta na istniejącym klonie; `--resume` kontynuuje ostatnią rozmowę |
| `cobi attach <id>` | projekt | wejście do tmux agenta w kontenerze |
| `cobi say <id> "tekst"` | projekt | wpisanie tekstu agentowi |
| `cobi say <id> < plik` | projekt | wklejenie pliku (np. uwag z review) jako jednej wiadomości |
| `cobi sync <id>` | projekt | agent dostaje najnowszy `origin/main`: paczka git w jego klonie i wiadomość, żeby ją scalił (i usunął paczkę). `apply` wie, co mu przekazano, i nie podaje tego z powrotem jako pracy agenta. Gdy agent nie działa, cobi uruchamia go sam (jak `cobi start <id> --resume`, w tmuksie agentów), czeka do 90 s, aż Claude ruszy, i wysyła wiadomość; jeśli nie ruszy, mówi, co uruchomić |
| `cobi kill <id>` | projekt | natychmiastowe ubicie kontenera (to samo co `k` w watch); klon zostaje, `cobi start <id>` uruchomi agenta od nowa |
| `cobi freeze <id>`, `cobi unfreeze <id>` | projekt | zamrożenie kontenera (to samo co `p` w cobi-tui): procesy stają od razu i zachowują pamięć, nie biorą CPU; `unfreeze` je wznawia. `freeze` odmawia, gdy kontener już jest zamrożony. `ls`, `watch` i TUI pokazują `frozen`. Własne zamrożenie nie wywołuje alarmu; zamrożenie przez monitoring bezpieczeństwa coi nadal tak |
| `cobi top <id>` | projekt | procesy w kontenerze taska, od najbardziej obciążających: PID, CPU %, pamięć, polecenie (to samo co `t` w cobi-tui). Linie poleceń pisze agent: znaki sterujące są usuwane, każde polecenie to jedna linia przycięta do szerokości terminala (200 znaków, gdy wyjście nie jest terminalem) |
| `cobi diff <id> [--color]` | projekt | nieprzejęte commity i ryzykowne pliki. Z zainstalowaną deltą (`git-delta`) w terminalu obok siebie, z kolorami składni (jej opcje z `[delta]` w gitconfig). Bez niej w `less -R` (w terminalu tekst agenta nigdy nie trafia do niego surowy); `--color` koloruje też do potoku (np. `cobi diff <id> --color \| less -R`) |
| `cobi try <id> [komenda]` | projekt | kod agenta w Twoim repo do testów, bez akceptacji |
| `cobi apply <id>` | projekt | przejęcie zmian jako staged (scalanie 3-way). Najpierw próba na kopii indeksu: przy konflikcie nic Twojego nie zmienia, wypisuje pliki i od razu robi to, co `--agent` (uruchamia agenta, gdy nie działa); gdy skończy, uruchom `apply` jeszcze raz. `--here`: sam |
| `cobi apply <id> [--here] --force` | projekt | przejęcie mimo czerwonych testów. Bez `--force` `apply` odmawia, gdy wynik testera dla tego commita to `fail` albo `timeout`, i pokazuje koniec logu; brak wyniku dla tego commita to tylko ostrzeżenie |
| `cobi apply <id> --agent` | projekt | Twoja bieżąca gałąź idzie do agenta jako paczka git (jak przy `sync`); agent ją scala i rozwiązuje konflikty, potem `cobi apply <id>` przechodzi czysto. Gdy konflikty są tylko w plikach `*.md` (tu albo w `sync`), agent scala bez testów, reviewera i seniora: jego bramka review sprawdza, że w merge'u ręcznie zmieniono tylko Markdown, a TUI pokazuje `docs-only merge, no review`. Zawsze agent trzyma jeden commit message na całą gałąź i to on trafia do `apply` |
| `cobi apply <id> --here` | projekt | znaczniki konfliktu trafiają do Twoich plików, rozwiązujesz je sam |
| `cobi apply <id> --resolved` | projekt | po `--here` i poprawkach: uznanie zmian za przejęte; odmawia, dopóki w plikach zostały znaczniki konfliktu |
| `cobi senior <id>` | projekt | przegląd seniora teraz (świeży kontener i klon); uwagi idą do agenta |
| `cobi test <id>` | projekt | testy projektu na zacommitowanej pracy agenta, w świeżym kontenerze (najwyżej 10 min; `x` w `cobi-tui`) |
| `cobi test --set '<polecenie>'` | projekt | polecenie testów tego projektu (zapisane w `state/`, nigdy w repo); `''` je kasuje |
| `cobi test --show` | projekt | pokazuje polecenie, które będzie użyte: Twoje albo zgadnięte z `origin/main` |
| `cobi rm <id> [--force]` | projekt | usunięcie kontenerów (także pozostawionych przez przerwane przebiegi seniora i testera) i klonów |
| `cobi ls` | wszędzie | tabela tasków, z kolumną `CONFLICTS`: pliki, które by się pokłóciły z `main` i z innymi taskami (`main:3 x-task:1`, `-` gdy nic) |
| `cobi watch` | wszędzie | awaryjnie, gdy `cobi-tui` się nie zbuduje: prosta tabela na żywo i powiadomienia, bez klawiszy (`Ctrl-C` kończy) |
| `cobi audit` | wszędzie | log audytu wszystkich tasków (dolny panel starego okna watch, bez TUI) |
| `cobi limits` | wszędzie | limity Claude (5h / 7d) jako fragment paska tmux |
| `cobi ls --json` | wszędzie | dla frontendów: wszystkie taski i limity jako jeden dokument JSON |
| `cobi top --json` | wszędzie | dla frontendów: CPU, pamięć, dysk i sieć kontenerów wszystkich działających agentów, jeden obiekt JSON na linię (jedno wywołanie `coi top` dla wszystkich) |
| `cobi peek <id> [--senior]` | projekt | dla frontendów: bieżący ekran agenta (z `--senior`: log ostatniego przeglądu seniora) jako zwykły tekst |
| `cobi events [--since <unix-ts>]` | wszędzie | dla frontendów: stany tasków, wywołania narzędzi agenta i zdarzenia bezpieczeństwa, jeden obiekt JSON na linię, aż do ubicia |
| `cobi tmux` | wszędzie | sesja agentów (poza tmux) albo brakujące okna tasków (w tmux) |
| `cobi build` | projekt | opcjonalnie: buduje (lub przebudowuje) obraz projektu z jego wersjami języków |
| `coi monitor` / `coi audit` / `coi top` | wszędzie | bezpieczeństwo, zdarzenia, zasoby |
| `coi kill <nazwa>` | wszędzie | twarde zatrzymanie kontenera |

JSON z `ls --json` i `events` to kontrakt w wersji 1, przykłady są w [tests/contract/](../tests/contract/). `events` najpierw
wysyła stan każdego tasku oraz ostatnie 20 wywołań narzędzi i najnowsze zdarzenia bezpieczeństwa (z `--since`: wszystkie od
tego czasu). Usunięcie tasku nie daje zdarzenia: widać je w `ls --json`. Stan `senior` znaczy, że przegląd się należy albo
trwa; uruchamiają go tylko sprawdzenia `cobi watch` (okno 1 z `cobi tmux` ma je też obok TUI).

## Gdy coś nie działa

| Objaw | Przyczyna i rozwiązanie |
|---|---|
| Claude w kontenerze pisze `Login expired · Please run /login` | coi kopiuje logowanie z hosta tylko przy starcie kontenera, a token na hoście się odświeżył. Wyjdź z Claude (`/exit`), potem `cobi start <id>`: nowy kontener dostanie świeżą kopię. Nie loguj się w kontenerze. |
| Claude „myśli” bez końca, 0 tokenów, a na hoście internet działa (raz po restarcie komputera tak, raz nie) | Docker ustawił w firewallu `FORWARD policy drop` i odciął kontenery Incusa. Patrz [Docker i Incus na jednym komputerze](#docker-i-incus-na-jednym-komputerze). |
| Ustawienia Claude z hosta (advisor, hooki, wtyczki, MCP, `CLAUDE.md`) nie działają w kontenerze | Tak ma być. cobi ma własną konfigurację, patrz [Konfiguracja Claude tylko dla cobi](#konfiguracja-claude-tylko-dla-cobi). |
| Nie da się pisać w Claude, `cobi ls` pokazuje `FROZEN` | Kontener jest zamrożony: przez Ciebie (`p` w TUI, `cobi freeze`; wznowisz przez `p` albo `cobi unfreeze <id>`) albo przez coi (`auto_pause_on_high = true` w `coi/config.toml`). Przyczynę pokaże `cobi audit`. Jeśli to fałszywy alarm: `cobi kill <id>`, potem `cobi start <id>`, a w razie potrzeby korekta progów w `coi/config.toml`. |
| Agent nie może pobrać pakietu albo strony | Domeny nie ma na allowliście. Sprawdź w `coi audit`, potem dopisz ją do `allowed_domains` w `coi/config.toml` albo, dla projektów z danym manifestem, w `coi/registries` (subdomeny wpisuje się osobno). |
| Okno agenta zniknęło | Claude się zakończył. Uruchom go ponownie: `cobi start <id>`. |
| `cobi rm` odmawia | Agent ma commity, których nie przejąłeś: `cobi diff <id>`. Porzucenie ich: `--force`. |
| Po `cobi kill` (albo `coi kill`) zostały zablokowane pliki w klonie | coi blokuje chronione pliki (`chattr +i`) na czas pracy kontenera, a twarde ubicie pomija ich odblokowanie. `cobi rm` sam uruchamia wtedy pusty kontener na klonie, który je odblokowuje, i kasuje jeszcze raz. |
| `cobi apply` odmawia | Jesteś na `main`/`master`, masz niezacommitowane zmiany, testy nie przeszły na tym commicie albo patch się nie nakłada. Komunikat mówi, które z tych. |
| Skróty `Ctrl-b` nie działają | Nie jesteś w tmux (`cobi tmux`) albo jesteś w tmux kontenera (`Ctrl-b d`). |

## Konfiguracja Claude tylko dla cobi

Twoja konfiguracja na hoście (`~/.claude`) i konfiguracja cobi są rozdzielone: zmiana jednej nie wpływa na drugą.

| Plik | Co ustawia |
|---|---|
| `box/claude-settings.json` | agent: model, effort, motyw, zmienne, hooki, pasek stanu |
| `box/cobi-CLAUDE.md` | agent: `CLAUDE.md` dla cobi, zasady pracy w kontenerze; tu dopisuj własne |
| `box/karpathy-guidelines.md` | agent: zasady pisania kodu, zawsze wczytane ([źródło](https://github.com/multica-ai/andrej-karpathy-skills)) |
| `box/agents.json` | reviewer |
| `box/senior-claude`, `box/senior-prompt.md` | senior: model, effort i polecenie |
| `box/ponytail-plugin/` | skille ponytail |

Zmiany działają od następnego startu Claude: `/exit`, potem `cobi start <id> --resume` (rozmowa zostaje). Kontener widzi te pliki tylko do odczytu. Z hosta wchodzi
samo logowanie. Ustawienia i `CLAUDE.md` z repozytorium projektu działają normalnie.

## Docker i Incus na jednym komputerze

Docker domyślnie blokuje przekazywanie ruchu (`FORWARD policy drop`), co odcina też kontenery Incusa. Blokada zostaje, bo
chroni kontenery przed siecią lokalną. Dodajemy tylko wyjątek: kontenery Incusa mogą łączyć się na zewnątrz i dostają
odpowiedzi, ale nikt z sieci nie połączy się z nimi. Reguły pochodzą z
[dokumentacji Incusa](https://linuxcontainers.org/incus/docs/main/howto/network_bridge_firewalld/). Raz, z sudo:

```bash
sudo mkdir -p /etc/systemd/system/docker.service.d
sudo tee /etc/systemd/system/docker.service.d/incus.conf <<'EOF'
[Service]
ExecStartPost=-/usr/sbin/iptables -I DOCKER-USER -i incusbr0 -j ACCEPT
ExecStartPost=-/usr/sbin/iptables -I DOCKER-USER -o incusbr0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
EOF
sudo systemctl daemon-reload
```

Docker doda je przy każdym swoim starcie. Allowlisty coi to nie zmienia, pilnuje jej osobna tabela `ip coi`.
Ostrzeżenie `iptables sudo` w `coi health` można zignorować: nie dajemy coi dodatkowego sudo.
