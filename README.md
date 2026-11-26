# Where Is My Space?

**Trova cosa occupa spazio e scopri cosa è cresciuto tra due scansioni.**

Where Is My Space? è un analizzatore di spazio disco per Windows che funziona offline. Puoi analizzare un’unità intera o una singola cartella, vedere subito i primi risultati e risalire dai progetti più grandi fino al singolo file.

[Scarica Where Is My Space? per Windows x64](https://github.com/CeratoDavide84/WhereIsMySpace/releases/latest) · [Guida tecnica](docs/guida-tecnica.md)

![La vista Esplora mostra lo stesso progetto selezionato nell’elenco e nella treemap](docs/treemap-m2.jpg)

## Cosa puoi fare

| Vista | A cosa serve |
| --- | --- |
| **Unità** | Controlla lo spazio libero e avvia l’analisi di un disco o di una cartella. Puoi configurare esclusioni e scegliere dove tenere l’indice. |
| **Esplora** | Usa l’elenco e la treemap sincronizzati per capire quali voci occupano più spazio. Ordina per nome, dimensione, quota della cartella o ultima modifica. Puoi aprire la posizione in Esplora file e copiare i percorsi selezionati. |
| **Crescita** | Confronta le ultime due scansioni dello stesso perimetro per individuare file o cartelle nuovi, rimossi o ridimensionati. |
| **Da esaminare** | Individua possibili candidati da controllare, tra cui output di build .NET, Flutter e CMake, cache, pesi AI e checkpoint. |

Puoi selezionare più elementi e spostarli nel **Cestino** con una sola conferma. La barra di avanzamento indica l’elemento in corso e gli esiti. I suggerimenti sono solo da esaminare e ogni spostamento richiede una tua scelta.

## Download e primo avvio

1. Apri [l’ultima Release](https://github.com/CeratoDavide84/WhereIsMySpace/releases/latest) e scarica il file ZIP **Windows-x64** dagli **Assets**.
2. Estrai tutto lo ZIP in una cartella. Lascia le DLL e la cartella `data` accanto a `where_is_my_space.exe`.
3. Avvia `where_is_my_space.exe`. In **Unità**, scegli **Analizza** per un disco oppure **Scegli cartella** per limitare la scansione.
4. Apri **Esplora** per vedere i risultati. Dopo una seconda scansione con le stesse esclusioni, usa **Crescita** per vedere dove è cambiato lo spazio occupato.

| Sistema | Disponibilità |
| --- | --- |
| **Windows 11 x64** | Pacchetto portatile disponibile. L’allocazione su disco e l’aggiornamento incrementale sfruttano NTFS. |
| **macOS** | Supporto da implementare e collaudare. |
| **Linux** | Supporto da implementare e collaudare. |

## Come leggere i risultati

**Logica** è la lunghezza dei file. **Su disco** è lo spazio allocato che l’app riesce a misurare. Quando l’allocazione è disponibile, gli hard link vengono conteggiati una sola volta per lo spazio su disco. **Copertura** segnala percorsi esclusi, accessi negati e altri casi che limitano la misura.

**Riapertura e aggiornamento.** L’app riapre l’ultimo risultato salvato. Su NTFS usa il journal USN quando disponibile per rileggere le voci interessate dalle modifiche. Se il journal contiene lacune, l’app le segnala e indica quando serve rianalizzare il perimetro.

**Dati locali.** La scansione legge i metadati del filesystem. Lo storico e le impostazioni vengono salvati sul computer, per impostazione predefinita in `%LOCALAPPDATA%\WhereIsMySpace\index`. Le scansioni funzionano senza servizi online.

**Cestino.** Lo spostamento è disponibile sui dischi fissi NTFS compatibili con il Cestino di Windows. I file spostati continuano a occupare spazio finché restano nel Cestino.

## Sviluppo e segnalazioni

La [guida tecnica](docs/guida-tecnica.md) documenta la compilazione, il comportamento dell’indice, i collaudi NTFS e i benchmark riproducibili. Il [piano di implementazione](PIANO_IMPLEMENTAZIONE_DISCO.md) descrive l’architettura e le tappe del progetto.

Per segnalare un problema, usa [GitHub Issues](https://github.com/CeratoDavide84/WhereIsMySpace/issues) e indica la versione dell’app, il sistema e il filesystem. Se alleghi una schermata o un log, rimuovi i nomi e i percorsi privati.
