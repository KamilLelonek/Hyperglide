# Hyperglide

**Ustawienia** otworzysz kołem zębatym w pasku Hyperglide, przez **⌘,** w aktywnym pasku albo mówiąc „Otwórz ustawienia Hyperglide”. W menu macOS nadal działa **ikona fali → Settings**. W sekcji **Commands** kliknięcie kopiuje przykład do schowka. Przełącznik **Uruchamiaj przy starcie systemu** w **Settings → Behavior** (oraz w menu ikony fali) uruchamia Hyperglide po zalogowaniu cicho w tle na pasku menu, bez otwierania paska ani ustawień.

## Instalacja

**[Pobierz Hyperglide 0.6.0 Preview 4 (DMG)](https://drive.google.com/uc?id=1OVC8oh-VhNqM9kkwpHwy0VkDAfvKEsA1&export=download)** · build 18 · Apple Silicon · macOS 14 lub nowszy

To wersja testowa podpisana certyfikatem Developer ID i notaryzowana przez Apple. Publiczny kod na gałęzi `main` odpowiada tej wersji (0.6.0 Preview 4, build 18).

Preview 4 dodaje logowanie do Codexa przez ChatGPT w przeglądarce i nową listę dostawców w **Ustawienia → AI**. Codex CLI nadal jest wymagane. Przed stabilną wersją 0.6.0 trzeba jeszcze ręcznie sprawdzić nowe logowanie na oddzielnym profilu. Pełny proces ustawiania kluczy API jest nadal rozwijany.

Dysk Google może wyświetlić informację, że nie może przeskanować pliku. Suma SHA-256 instalatora wynosi `6bbcc19da7d46014c0973f73b6764cd6874af0a94cc302ebab55ad2fd7665a1e`.

1. Pobierz DMG z linku powyżej i zamknij działającą kopię Hyperglide. Jeśli [budujesz Preview 4 ze źródeł](../README.md#build-and-open), pomiń krok 2.
2. Otwórz obraz DMG i przeciągnij `Hyperglide.app` na skrót folderu `Applications`. Jeśli masz uruchomione starsze `Glide.app`, zamknij je wcześniej; przy pierwszym starcie Hyperglide przeniesie automatycznie Twoje ustawienia, klucze z Pęku kluczy, notatki i pobrane modele mowy (bez usuwania starych ustawień Glide).
3. Pierwsze uruchomienie: otwórz **Hyperglide** z folderu Aplikacje. Aplikacja nie ma ikony w Docku - na pasku menu pojawi się ikona fali, a pasek poleceń otworzysz domyślnym skrótem **⌃⌥Space** (Control + Option + spacja).
4. Uprawnienia macOS: przy pierwszym starcie Hyperglide i system macOS poproszą o nadanie uprawnień w **Ustawienia systemowe → Prywatność i ochrona**:
   - **Dostępność (Accessibility)** - odczyt kontrolek aktywnej aplikacji, klikanie, pisanie oraz działanie globalnych skrótów i podwójnego Escape;
   - **Nagrywanie ekranu (Screen Recording)** - wykonywanie zrzutów ekranu i klipów Astry;
   - **Mikrofon** i **Rozpoznawanie mowy** - przy pierwszym użyciu poleceń głosowych lub trybu rozmowy.
   Po przejściu z `Glide.app` trzeba nadać powyższe uprawnienia ponownie oraz ponownie włączyć **Uruchamiaj przy starcie systemu**, jeśli z niego korzystasz.

### Pasek i schowek w nagraniach i transmisjach (od Preview 3)

W sekcji **Ustawienia → Zachowanie → Nagrywanie i transmisje** znajdziesz dwie niezależne opcje.

- **Pokaż pasek Hyperglide w nagraniach i transmisjach** pozwala widzom zobaczyć polecenia, transkrypcję i odpowiedzi.
- **Pokaż schowek z notatkami w nagraniach i transmisjach** pozwala pokazać zapisany tekst i zrzuty ekranu. Jeśli okno jest już otwarte, zmiana działa od razu. Aby je otworzyć, powiedz „Pokaż notatki” lub kliknij zakładkę obok mikrofonu.

Po zamknięciu aplikacji obie zgody wygasają. Przed transmisją sprawdź podgląd na przykładowej notatce. Nawet przy wyłączonej opcji macOS może pokazać okno w nagraniu.

## Pierwsze 30 sekund

1. Przytrzymaj **⌃⌥Space** (Control + Option + spacja). Gdy zobaczysz falę, powiedz „Zapisz notatkę. Przygotować pomysły do odcinka”. Puść skrót. W czasie trzymania pauzy nie wysyłają części zdania.
2. Przytrzymaj skrót jeszcze raz i powiedz „Pokaż notatki”. Możesz też kliknąć zakładkę przy mikrofonie albo wybrać **Schowek z notatkami** w menu.
3. Naciśnij **⌃⌥Space** krótko. Wpisz polecenie albo wybierz **Rozmowa ⌘D**. Po pauzie Hyperglide wysyła wypowiedź i słucha dalej. Długość pauzy zmienisz w **Voice**.

**Esc** anuluje nagrywanie podczas trzymania skrótu. Dwa naciśnięcia **Esc** w ciągu sekundy zatrzymują działające zadanie agenta. W **Settings → Shortcuts** można zmienić globalne skróty. W **Settings → Voice** wybierasz mikrofon tylko dla Hyperglide. Wyłączenie **Push-to-Talk Sounds** w menu wycisza sygnały początku i końca.

## Rozmowa i odpowiedzi

| Chcesz | Użyj | Co kończy wypowiedź |
| --- | --- | --- |
| Wydać jedno polecenie | Przytrzymaj **⌃⌥Space** | Puszczenie skrótu wysyła całość i wyłącza mikrofon |
| Dopytywać bez trzymania klawiszy | **⌃⌥D** w każdej aplikacji, **⌘D** w aktywnym pasku lub mikrofon | Pauza wysyła słowa. Kwadrat, kolejne **⌃⌥D** albo **⌘D** w aktywnym pasku wysyła ostatnie słowa i zamyka mikrofon |
| Podyktować tekst do pola w innej aplikacji | Dyktowanie macOS lub własne narzędzie do dyktowania | Oba tryby Hyperglide kierują wypowiedź do asystenta. Wpisanie tekstu w inne miejsce wymaga osobnego polecenia |

**⌃⌥D** pokazuje pasek, ale nie zabiera klawiatury: możesz dalej pisać w swojej aplikacji. Skrót zmienisz lub wyłączysz w **Settings → Shortcuts**. Głosem działa „Włącz rozmowę” i „Zakończ rozmowę”.

W rozmowie **Esc** wyłącza mikrofon i odrzuca bieżącą wypowiedź. Wcześniejsze polecenia mogły już wystartować. Kliknij ikonę dwóch kartek, żeby skopiować odpowiedź. **New Conversation** czyści historię paska, która mieści do 200 wiadomości w pamięci. Osobno zapisane notatki zostają.

### Wygląd paska

Wybierz **ikona fali w menu macOS → Wygląd paska** albo **⌘, → Behavior → Wygląd paska**. Zmiana działa od razu. Zachowuje szkic, rozmowę i model. Hyperglide zapamiętuje wybór po ponownym uruchomieniu.

1. **Hybrydowy** zostawia ostatnią odpowiedź nad polem rozmowy. Kliknij **Historia**, żeby przejrzeć starsze pytania. Kliknięcie starszego pytania zwija lub rozwija jego odpowiedź. **Zwiń** wraca do ostatniej odpowiedzi. Przytrzymanie skrótu pokazuje samą falę. Podczas rozmowy przez **⌘D** pod odpowiedzią pojawiają się Twoje słowa i licznik mikrofonu. W czasie pracy bez aktywnego mikrofonu albo szkicu mały wskaźnik z przyciskiem Stop zajmuje prawy górny róg. Odpowiedź i prośby o zgodę wracają na miejsce paska. To domyślny widok w nowych instalacjach.
2. **Klasyczny** przywraca układ z wersji 0.3.0. Odpowiedź pojawia się pod dyktowanym tekstem. Po otwarciu pola do pisania widać historię z podpisami **Ty** i **Hyperglide**.

## Mikrofon i model transkrypcji

1. W pasku kliknij koło zębate lub naciśnij **⌘,** i otwórz **Voice**. Model mowy wybierasz niezależnie od modelu, który odpowiada na Twoje pytania.
2. Wybierz [Parakeet TDT v3](https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml) albo Cohere Transcribe 2 Nano. Oba obsługują język polski. **Pobierz i użyj** pobiera brakujące pliki. **Wybierz** przełącza na już zainstalowany model. Na gotowość trzeba czasem poczekać podczas pierwszego uruchomienia. Apple Speech nie wymaga dodatkowego pakietu Hyperglide.
3. Ustaw **Polski** i mikrofon. Przycisk ze strzałką odświeża listę urządzeń. **Sprawdź mikrofon** rejestruje do sześciu sekund w pamięci, pokazuje sygnał i korzysta z gotowego modelu lokalnego, aby wypisać usłyszane słowa i spodziewane działanie. Ta próba nie wysyła nic do agenta. Zamknięcie okna, wyjście z Voice lub rozpoczęcie normalnego nasłuchu anuluje próbę.
4. Powiedz **„Ustaw poziom rozumowania na wysoki”**. Poza testem zmiana jest możliwa między zadaniami i tylko w zakresie obsługiwanym przez wybrany model. Powiedz „ustaw poziom rozumowania na średni”, żeby wrócić do Medium. Słowo „efekt” samo w sobie nie jest nazwą ustawienia.

Gdy model lokalny jest gotowy, przytrzymanie skrótu korzysta tylko z niego: w trakcie widzisz falę, a tekst pojawia się po puszczeniu. Dopóki model się ładuje, zastępuje go Apple Speech. Wyłącz **Przytrzymanie skrótu · transkrypcja bez Apple**, jeśli wolisz widzieć słowa na żywo. Jeśli ten przełącznik włączysz samodzielnie, Hyperglide przy niegotowym modelu odmówi nagrania, zamiast użyć Apple. Mikrofon włącza się już w chwili naciśnięcia skrótu, żeby nie ucinać pierwszego słowa. Krótkie naciśnięcie od razu kasuje to nagranie i wyłącza mikrofon. Rozmowa **⌘D** nadal korzysta z Apple do wyświetlania słów na żywo. Lokalna transkrypcja nie zmienia tego, dokąd trafia rozpoznane polecenie.

## Własne komendy

1. W **Commands** kliknij **Dodaj komendę** albo plus przy wbudowanej komendzie.
2. Wpisz np. „myśl mocniej” i wybierz **Ustaw poziom rozumowania na wysoki**. Możesz także wybrać **Własne polecenie dla asystenta** i wpisać stałą instrukcję. Po użyciu tej frazy instrukcja zostanie przekazana do modelu tak jak zwykłe polecenie.
3. Zapisz i wpisz frazę w polu **Sprawdź frazę bez uruchamiania…**. Do polecenia oznaczonego wielokropkiem dopowiedz tekst, np. treść notatki. Ołówek edytuje własną komendę, a kosz ją usuwa. Wbudowane polecenia są nadal dostępne.

Własne frazy i instrukcje są zapisane lokalnie w ustawieniach aplikacji. Nie umieszczaj w nich haseł ani kluczy. Działania zachowują standardowe potwierdzenia, również przed startem nagrywania.

## Wskazówki na ekranie

Zapytaj „Gdzie zmienić model?”. Hyperglide może wskazać przycisk strzałką, podświetlić wartość, zaznaczyć narożniki sekcji albo zakreślić okrągłą kontrolkę. Przy braku podpisu używa nazwy kontrolki, jeśli jest dostępna i odpowiednia, albo krótkiej wskazówki. Ponowne oznaczenie tego samego celu zastępuje wcześniejszą figurę.

Przy dwóch lub więcej równocześnie oznaczonych celach Hyperglide pokazuje numery w kolejności wskazywania. Poprawienie podpisu tej samej kontrolki nie dodaje kolejnego kroku. Notatki i odręczne linie pozostają poza numeracją.

Domyślnie ruch myszy o ponad 6 punktów usuwa wszystkie wskazówki. Pozostawione w bezruchu znikają 8 sekund po zakończeniu zadania. **Settings → Behavior → Screen drawings** pozwala wyłączyć każdą opcję oddzielnie. Aby zachować podpisy do nagrania, wyłącz obie i powiedz „Wyczyść adnotacje” po ujęciu. Rozpoczęcie kolejnego zadania także usuwa poprzednie oznaczenia.

## Schowek z notatkami

| Powiedz albo wpisz | Co zapisuje lub otwiera Hyperglide |
| --- | --- |
| „Zapisz notatkę. Lepszy początek filmu” | Podyktowany tekst |
| „Zapisz to” | Jeden zrzut całego ekranu pod kursorem w chwili wykonania komendy |
| „Zapisz to z notatką. Podoba mi się animacja na dole” | Zrzut z własnym opisem |
| „Zapisz zaznaczenie” | Tekst zaznaczony w aktywnym polu aplikacji, jeśli macOS go udostępnia |
| „Zapisz schowek” | Skopiowany tekst lub obraz |
| „Pokaż notatki” | Wyszukiwarkę, podgląd, edycję i kopiowanie |
| „Skopiuj ostatnią notatkę” | Najnowszy obraz albo tekst w schowku macOS, gotowy do wklejenia |

Hyperglide odczytuje schowek do notatki wyłącznie na polecenie. Pomija pliki i treść oznaczoną jako poufna lub tymczasowa. Gdy aplikacja nie udostępnia zaznaczenia, użyj **⌘C** i powiedz „Zapisz schowek”. W **Settings → Behavior** ustawienie **Screenshots → Never** blokuje zapis nowych zrzutów.

Materiały są w `~/Library/Application Support/Hyperglide/Notes/`. Każdy folder zawiera `note.json` i opcjonalnie `image.jpg`. Pliki są lokalne i nie mają osobnego szyfrowania. Wyszukiwanie obejmuje treść, opis i nazwę aplikacji, bez OCR zdjęć. W oknie schowka **⌘N** tworzy wpis. Kliknięcie kosza wymaga potwierdzenia i przenosi cały folder notatki do Kosza macOS.

## Model, effort i Astra

W pasku kliknij nazwę modelu, aby go zmienić. Kliknij poziom obok, aby odsłonić suwak. Przesuń kółko albo skorzystaj z klawiszy strzałek. Zmiana zachowuje szkic. Poziomy są dostępne dla Claude Code i obsługiwanych modeli Codexa. Hyperglide pamięta wybór dla każdego modelu Codexa.

- „Przełącz na Astrę” wybiera **Codex · GPT-6.3 Astra**.
- „Ustaw effort na wysoki” zmienia poziom na **High**. Dostępne wartości zależą od modelu.
- „Wróć do Sonneta” przywraca Claude Code.

### Wybór dostawcy AI

1. Otwórz **Ustawienia → AI** i rozwiń **Dodaj dostawcę**. Możesz też wybrać **+ Dodaj dostawcę…** w menu modelu na pasku. Przeglądanie listy nie zmienia aktywnego modelu.
2. Wybierz grupę **Konto**, **OpenCode**, **Lokalnie**, **Klucz API** lub **Własny serwer**. Kliknij **Konfiguruj**.
3. Jeśli używasz własnego serwera, najpierw sprawdź jego adres. Jeśli dostawca wymaga klucza API, wklej go i kliknij **Zapisz** obok pola klucza. Wybierz model i kliknij **Testuj połączenie**, aby wysłać krótkie zapytanie testowe.
4. Kliknij **Użyj modelu**, aby przełączyć się na tego dostawcę. **Zapisz** zachowuje konfigurację bez przełączania. Przy aktywnym dostawcy przycisk nazywa się **Zapisz i używaj**.

### Logowanie do Codexa przez ChatGPT

1. Zainstaluj [Codex CLI](https://developers.openai.com/codex/cli/). Hyperglide go nie zawiera. Potrzebujesz też konta ChatGPT z dostępem do Codexa.
2. W **Ustawienia → AI → Dodaj dostawcę** znajdź **Codex (logowanie ChatGPT)** w grupie **Konto** i kliknij **Konfiguruj**.
3. Kliknij **Zaloguj przez ChatGPT** i dokończ logowanie w przeglądarce. Masz na to 5 minut. Jeśli widzisz już **Zalogowano przez ChatGPT**, pomiń ten krok.
4. Wybierz model i kliknij **Użyj modelu**. **Odśwież modele** pobiera listę modeli z konta.

Hyperglide i Codex CLI na tym Macu korzystają ze wspólnej sesji. Jeśli Codex używa klucza API lub innego konta, Hyperglide zapyta przed zmianą sesji. Aby zalogować się ręcznie, uruchom `codex login` w Terminalu, a potem kliknij **Sprawdź ponownie** w Hyperglide.

Dostawca **OpenAI** w grupie **Klucz API** korzysta z klucza i osobnego rozliczenia.

### Astra Clips

**Astra Clips** wymaga osobnej zgody w ustawieniach, wybranej Astry, dostępnego skrótu, dozwolonych zrzutów, wejścia obrazu i uprawnienia do nagrywania ekranu. Włącz klipy, odtwórz materiał i trzymaj **⌃⌥V**. Po zwolnieniu skrótu lub po 10 sekundach Hyperglide przesyła do OpenAI do 20 klatek z ekranu pod kursorem i dźwięk systemowy. Mogą być widoczne i słyszalne inne aplikacje. Klip nie zawiera mikrofonu. W czasie nagrywania **Esc** odrzuca materiał. Po wysłaniu zatrzymanie analizy nie cofa transmisji. Wynik jest opisem do czytania, bez wykonywania poleceń.

## Screen Studio

W Screen Studio włącz lokalny serwer MCP. Wybierz wcześniej właściwy mikrofon, kamerę oraz dźwięk systemu.

| Komenda | Efekt |
| --- | --- |
| „Rozpocznij nagrywanie” | Hyperglide pyta o potwierdzenie. Screen Studio wybiera ekran pod kursorem w chwili rozpoczęcia. |
| „Dodaj marker” | Oznacza bieżący moment |
| „Wstrzymaj nagrywanie” albo „Zatrzymaj nagrywanie” | Pauza |
| „Wznów nagrywanie” | Kontynuacja |
| „Zakończ nagrywanie” | Zapis projektu i otwarcie w edytorze |
| „Status nagrywania” | Sprawdzenie stanu, czasu i liczby markerów oraz synchronizacja trybu prezentacji |
| „Wyczyść adnotacje” | Usunięcie rysunków Hyperglide |

Do nagrywania strzałek i podpisów wybierz **ekran albo obszar**. Przy pojedynczym oknie osobna nakładka Hyperglide może nie trafić do filmu. W **Behavior → Screen drawings** włącz **Presentation Mode · Screen Studio** przed ręcznym startem. Jeśli chcesz pokazać kroki bez znikania po ruchu myszą, wyłącz oba przełączniki usuwania. Powiedz np. „Pokaż mi po kolei, gdzie wybrać model, poziom rozumowania i przycisk wysyłania”. Po ujęciu powiedz „Wyczyść adnotacje” i wyłącz ręczny tryb prezentacji.

Tryb **Presentation Mode** udostępnia adnotacje nagrywarce i wyłącza sygnały PTT, czytanie odpowiedzi, poświatę i przyciski usuwania. Hyperglide włącza go przy rozpoczęciu nagrania z własnego paska. Jeśli nagrywasz ręcznie, użyj przełącznika w menu lub sprawdź status. Mikrofon Screen Studio może zarejestrować Twoje komendy. Po błędzie lub przekroczeniu czasu sprawdź status przed kolejną próbą.

## T3 Code

„Otwórz T3 Code” uruchamia aplikację lub przenosi ją na pierwszy plan. „Wpisz w T3 Code. Przygotuj testy do tej zmiany” przygotowuje szkic. Hyperglide wkleja go tylko po wykryciu pustego pola wiadomości. W innych przypadkach zastępuje zawartość schowka szkicem i informuje o **⌘V**. Wysyłka, wybór projektu, wątku i agenta pozostają po Twojej stronie.

## Nazwa w komendach

W komendach z nazwą aplikacji, np. „Otwórz ustawienia Hyperglide” albo „Włącz rozmowę z Hyperglide”, działa też dawna nazwa Glide. Rozpoznawane są typowe zapisy mowy: „hyper glide”, „hajperglajd”, „hajper glajd” i „hiperglajd”.

## Polecane ustawienia

Nowe instalacje startują z poniższymi wartościami domyślnymi (wcześniej zapisane ustawienia użytkownika zawsze mają pierwszeństwo):

| Ustawienie | Wartość domyślna | Dlaczego |
| --- | --- | --- |
| Model | `sonnet` (Balanced) | Daje wyższą skuteczność w wieloetapowych zadaniach na ekranie przy zachowaniu dobrej szybkości. |
| Effort | `low` | Ogranicza opóźnienie na myślenie między kolejnymi krokami sterowania. |
| Max steps per task | `80` | Zapewnia zapas kroków dla dłuższych zadań bez przedwczesnego przerywania. |
| Wygląd paska | Hybrydowy | Zachowuje ostatnią odpowiedź nad polem wpisywania i zwija się podczas pracy. |
| Pauza rozmowy (⌘D) | `0,7 s` (Stała pauza) | Szybko wysyła krótkie polecenia głosowe w przewidywalnym momencie. |
| Model mowy | `Parakeet TDT v3` | Działa szybko na Neural Engine, obsługuje szeroki zestaw języków (w tym polski) i korzysta z fallbacku Apple dla nieobsługiwanych języków. |
| Język | Systemowy | Dopasowuje się automatycznie do języka macOS, dopóki nie wskażesz innego. |
| Start z systemem | Wyłączony | Nie dodaje aplikacji do elementów logowania bez wyraźnej zgody użytkownika. |
| Log pomiarów | Wyłączony | Nie zapisuje plików pomiarowych na dysku, dopóki świadomie go nie włączysz. |
| Custom instructions | Puste | Pozwala zacząć bez narzuconych reguł i dopisać własne preferencje. |

> **Wskazówka:** Kto mówi z namysłem i robi dłuższe przerwy między myślami, może wydłużyć pauzę rozmowy do `1,5 s` albo włączyć wykrywanie ciszy (**Settings → Voice → Koniec wypowiedzi (⌘D) → Automatycznie (cisza)**).

Opcjonalny, neutralny szablon do wklejenia w **Custom instructions**:

```text
Odpowiadaj w tym samym języku, w którym zadaję polecenie (po polsku lub po angielsku).
Pisz zwięźle i konkretnie - podawaj efekt działania albo dokładną przyczynę blokady.
Przed wysłaniem wiadomości lub e-maila, zakupem, wysłaniem formularza albo usunięciem plików zatrzymaj się i poproś o potwierdzenie.
Gdy pytam „jak” albo „gdzie” coś zrobić w aplikacji, wskaż elementy na ekranie strzałkami lub podświetleniem zamiast klikać za mnie.
```

## Prywatność

Polecenia rozpoznane lokalnie obsługuje aplikacja. Swobodny tekst trafia do wybranego modelu wraz z kontekstem ekranu zgodnie z ustawieniami. Błąd rozpoznania mowy może sprawić, że fraza zostanie potraktowana jako swobodny tekst. Do poufnych zapisków używaj **⌘N** w schowku. Rozpoznawanie na żywo używa mechanizmów Apple, które mogą skorzystać z serwerów Apple. W zwykłym trybie gotowy model lokalny przygotowuje ostateczny tekst. Jeśli nie zdąży lub zwróci nieprawdopodobny zapis, Hyperglide korzysta z transkrypcji Apple. W trybie przytrzymania bez Apple nie ma tego przełączenia. Codex może dołączać globalne instrukcje z `~/.codex/AGENTS.md`. Konto ChatGPT ma własne limity.

Przed zrzutem usuń z ekranu poufne treści. Hyperglide pomija wartości zabezpieczonych pól w drzewie dostępności. Widoczne informacje mogą jednak zostać uwiecznione na obrazie.

## Wymagania

- **macOS 14+, Apple Silicon** - lokalne modele mowy (Parakeet TDT v3 i Cohere Transcribe 2.0 Nano) działają przez Core ML na układzie Neural Engine.
- `scripts/build_app.sh` buduje paczkę wyłącznie dla `arm64` i na Macach Intel kończy się komunikatem błędu. Bezpośrednie budowanie ze źródeł przez `swift build` na Intelu nie było weryfikowane i nie jest wspierane.
- Xcode 26+ (Swift 6.2+) lub zgodne narzędzia wiersza poleceń do zbudowania paczki przez `scripts/build_app.sh` (korzysta z `Package@swift-6.2.swift`, budując wyłącznie rozpoznawanie mowy z FluidAudio).

## Budowanie i weryfikacja

```sh
nice -n 15 swift test -j 1
nice -n 15 bash scripts/build_app.sh
codesign --verify --deep --strict build/Hyperglide.app
open build/Hyperglide.app
```

Zamknij wcześniej drugą uruchomioną kopię aplikacji, bo obie używają tych samych skrótów. Hyperglide używa własnego identyfikatora `app.hyperglide.mac` oraz folderów `~/Library/Application Support/Hyperglide` i `~/Library/Caches/Hyperglide`, dzięki czemu nie koliduje z oryginalnym Glide. Przy pierwszym uruchomieniu przenosi jednorazowo ustawienia, klucze z Pęku kluczy, notatki, pobrane modele mowy i logi pomiarów ze starszych wydań (bez nadpisywania nowych danych i bez kasowania starej domeny ustawień). Zmiana identyfikatora wymaga ponownego nadania uprawnień macOS oraz ponownego włączenia opcji **Uruchamiaj przy starcie systemu** (element logowania `SMAppService` jest powiązany z identyfikatorem aplikacji).

Testy z prawdziwym kontem Codex i lokalnym Screen Studio są opcjonalne. Pierwsze wysyłają syntetyczny tekst, obrazy i audio do OpenAI. Drugie odczytują stan dostępności nagrywania.

```sh
GLIDE_CODEX_SMOKE=1 SCREEN_STUDIO_LIVE=1 nice -n 15 swift test -j 1
```
