#!/bin/bash
#Ładowanie configu
DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
if [ -f "$DIR/config.cfg" ]; then
    source "$DIR/config.cfg"
else
    echo "BŁĄD: Nie znaleziono pliku config.cfg!"
    exit 1
fi

####zmienne i funkcje####

#Ustalenie obecnego okresu (np. miesiac_rok)
OBECNY_OKRES=$(date +"$OKRES_FORMAT")
#Nazwa pliku logu
PLIK_LOGU="$KATALOG_LOGOW/backup_$OBECNY_OKRES.log"

# Funkcja logowania
loguj() {
    local POZIOM=$1
    local KOMUNIKAT=$2
    local DATA=$(date "+%Y-%m-%d %H:%M:%S")
    
    #Tworzenie logów jeśli nie istnieje
    if [ ! -d "$KATALOG_LOGOW" ]; then
        mkdir -p "$KATALOG_LOGOW"
    fi
    
    echo "[$DATA] [$POZIOM] $KOMUNIKAT" | tee -a "$PLIK_LOGU"
}

#Obsługa pliku LOCK (nie uruchomi sie 2 razy w tym samym czasie)
if [ -f "$PLIK_LOCK" ]; then
    loguj "ERROR" "Plik blokady $PLIK_LOCK istnieje. Skrypt już działa lub nie został poprawnie zamknięty."
    exit 1
fi

#Utworzenie blokady (nie wchodzić bo skrypt działa)
touch "$PLIK_LOCK"

#Sprzątaczka (usuwa lock i tmp)
czyszczenie() {
    rm -f "$PLIK_LOCK"
    rm -rf "$KATALOG_TMP"
    loguj "INFO" "Koniec działania skryptu. Usunięto blokadę."
}
trap czyszczenie EXIT

loguj "INFO" "-Zaczynanie zadania backupu-"

####sprawdzanie gruntu :D####

#Sprawdzanie wolnego miejsca na dysku
WOLNE_MIEJSCE=$(df "$LOKALNY_KATALOG_KOPII" --output=avail | tail -1)
if [ "$WOLNE_MIEJSCE" -lt 512000 ]; then # ok 500MB
    loguj "WARNING" "Mało miejsca na dysku lokalnym ($WOLNE_MIEJSCE KB)!"
fi

#Tworzenie katalogów
KATALOG_BIEZACY="$LOKALNY_KATALOG_KOPII/okres_$OBECNY_OKRES"
KATALOG_ZASOBY="$KATALOG_BIEZACY/zasoby_archiwalne"
KATALOG_REPO="$KATALOG_BIEZACY/repozytoria"

#Jeśli katalog bieżący nie istnieje, tworzymy go a jeśli nie to stworzymy z górnego kodu
mkdir -p "$KATALOG_ZASOBY"
mkdir -p "$KATALOG_REPO"

loguj "INFO" "Używany katalog bieżący: $KATALOG_BIEZACY"

####Kopia lokalna####

for ZRODLO in "${KATALOGI_ZRODLOWE[@]}"; do
    if [ ! -e "$ZRODLO" ]; then
        loguj "ERROR" "Katalog źródłowy nie istnieje: $ZRODLO"
        continue
    fi

    NAZWA_ZASOBU=$(basename "$ZRODLO")
    
    #Zabezpieczenie spacji w nazwie (zamiana na _)
    if [[ "$NAZWA_ZASOBU" == *" "* ]]; then
        NOWA_NAZWA=${NAZWA_ZASOBU// /_}
        loguj "WARNING" "Wykryto spację w nazwie '$NAZWA_ZASOBU'. Zmieniono na '$NOWA_NAZWA' w kopii docelowej."
        NAZWA_ZASOBU="$NOWA_NAZWA"
    fi

    #Sprawdzenie czy jest git
    if git -C "$ZRODLO" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        CEL_GIT="$KATALOG_REPO/$NAZWA_ZASOBU.git"
        loguj "INFO" "Wykryto repozytorium GIT: $ZRODLO"
        
        if [ -d "$CEL_GIT" ]; then
            loguj "INFO" "Aktualizacja repozytorium (git pull) dla $NAZWA_ZASOBU..."
            cd "$CEL_GIT" && git pull >> "$PLIK_LOGU" 2>&1
        else
            loguj "INFO" "Klonowanie repozytorium $NAZWA_ZASOBU..."
            git clone "$ZRODLO" "$CEL_GIT" >> "$PLIK_LOGU" 2>&1
        fi

    #Jeśli nie git to zwykły katalog
    else
        #Zwykła synchronizacja katalogu
        CEL_DIR="$KATALOG_ZASOBY/$NAZWA_ZASOBU"
        loguj "INFO" "Synchronizacja katalogu (rsync): $ZRODLO -> $CEL_DIR"
        
        # Rsync z wykluczeniami (eval do wykluczenia znaków specjalnych)
        eval rsync -a --delete $WYKLUCZENIA "$ZRODLO/" "$CEL_DIR/" >> "$PLIK_LOGU" 2>&1
        
        if [ $? -ne 0 ]; then
            loguj "ERROR" "Błąd rsync dla $ZRODLO"
        fi
    fi
done

####Archiwizacja starych plików####

loguj "INFO" "Sprawdzanie obecności starych plików do archiwizacji..."

#Szukamy LOKALNY_KATALOG_KOPII. Zaczynają się od "okres_" i nie są obecnym okresem

for KATALOG in "$LOKALNY_KATALOG_KOPII"/okres_*; do
    [ -e "$KATALOG" ] || continue
    
    NAZWA_KATALOGU=$(basename "$KATALOG")
    
    if [ "$NAZWA_KATALOGU" != "okres_$OBECNY_OKRES" ]; then
        loguj "INFO" "Znaleziono zakończony okres: $NAZWA_KATALOGU. Rozpoczynam archiwizację."
        
        #Sprawdzamy dostępność zdalnego hosta
        ping -c 1 -W 2 "$ZDALNY_HOST" > /dev/null 2>&1
        if [ $? -ne 0 ]; then
            loguj "ERROR" "Zdalny host $ZDALNY_HOST jest nieosiągalny! Przerywam archiwizację."
            continue
        fi
        
        #Kompresja do tar.gz
        NAZWA_ARCHIWUM="${NAZWA_KATALOGU}.tar.gz"
        mkdir -p "$KATALOG_TMP"
        
        loguj "INFO" "Kompresja $NAZWA_KATALOGU..."
        tar -czf "$KATALOG_TMP/$NAZWA_ARCHIWUM" -C "$LOKALNY_KATALOG_KOPII" "$NAZWA_KATALOGU"
        
        # Wysłanie na zdalny host (SSH/SCP)
        loguj "INFO" "Wysyłanie archiwum na $ZDALNY_HOST..."
        
        #Sprawdzamy czy folder na zdalnym hoscie istnieje
        ssh "$ZDALNY_UZYTKOWNIK@$ZDALNY_HOST" "mkdir -p $ZDALNY_KATALOG_ARCHIWUM"
        
        scp "$KATALOG_TMP/$NAZWA_ARCHIWUM" "$ZDALNY_UZYTKOWNIK@$ZDALNY_HOST:$ZDALNY_KATALOG_ARCHIWUM/"
        
        if [ $? -eq 0 ]; then
            loguj "INFO" "Transfer zakończony sukcesem. Usuwanie lokalnej kopii."
            rm -rf "$KATALOG"
            rm -f "$KATALOG_TMP/$NAZWA_ARCHIWUM"
        else
            loguj "ERROR" "Błąd transferu SCP. Lokalna kopia starego pliku została zachowana."
        fi
        
    fi
done

loguj "INFO" "Zadania zakończone."
####Koniec, w końcu.. 163 linii###