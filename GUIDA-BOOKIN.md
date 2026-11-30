# Book-in · prenotazioni

Gira sullo stesso sito e sullo stesso Supabase di Rush.

- Gestione (titolare e staff): https://rushv2.pages.dev/bookin/
- Pagina pubblica: https://rushv2.pages.dev/bookin/prenota.html#<indirizzo-del-locale>
- Link per canale (le statistiche mostrano da dove arrivano le prenotazioni):
  `prenota.html?c=google#<indirizzo>` · canali: `google`, `instagram`, `facebook`, `sito`
- Privacy: https://rushv2.pages.dev/bookin/privacy.html#<indirizzo-del-locale>

I link giusti, già pronti da copiare, sono in Book-in → Impostazioni → Pagina per i clienti.

## Installazione (una volta)
1. Supabase → SQL Editor → incolla tutto `supabase/bookin.sql` → Run.
   Si può rilanciare quando cambia: non cancella dati.
2. Supabase → Edge Functions → nuova funzione `bookin` con il codice di
   `supabase/functions/bookin/index.ts` → Deploy → impostazioni della funzione:
   **Verify JWT: off** (la verifica la fa il codice con CRON_SECRET).
3. Supabase → SQL Editor → `supabase/bookin-cron.sql` → Run
   (chiama la funzione ogni minuto, con lo stesso segreto del cron di Rush).
4. Supabase → Authentication → Sign In / Providers → **Allow anonymous sign-ins: on**
   (serve per i dispositivi dello staff, che entrano senza password).
5. GitHub Desktop → Commit → Push.

## Email ai clienti (conferma, promemoria, recensione)
1. Compra un dominio e crea un account su resend.com.
2. Resend → Domains → aggiungi il dominio → copia i record DNS nel pannello del dominio → aspetta "Verified".
3. Resend → API Keys → crea una chiave.
4. Supabase → Edge Functions → Secrets:
   - `RESEND_API_KEY` = la chiave di Resend
   - `BOOKIN_FROM` = `Book-in <prenotazioni@tuodominio.be>`
5. Book-in → Impostazioni → Email ai clienti → metti l'"Email del locale" → attiva.

Il mittente mostra il nome del locale; le risposte dei clienti vanno all'"Email del locale".
Senza Resend tutto il resto funziona: le email semplicemente non partono.

Cosa parte, e quando:
- Conferma: subito dopo la prenotazione, con il file per il calendario.
- Promemoria: il giorno prima dalle 10:00, con i pulsanti «Confermo» e «Annullo».
- Recensione (facoltativa): il giorno dopo la visita dalle 11:00, solo se è attiva e c'è il link Google.
- Annullamento: solo se è il ristorante ad annullare, dopo 2 minuti (se ci ripensi, non parte). Se annulla il cliente dal link, nessuna email.
- Nella conferma: pulsanti Indicazioni (serve l'indirizzo in Impostazioni), Google Calendar e «Avvisa gli amici» (WhatsApp); emoji dell'occasione nel titolo; richieste del cliente; «Che piacere rivederti, sarà la tua Nª visita» per chi è già venuto; meteo previsto se mancano 7 giorni o meno.
- Nota nelle email (Impostazioni → 5, facoltativa): una riga del locale, es. «Il tavolo resta riservato 15 minuti». Appare in conferma e promemoria.

## Staff
- Impostazioni → Accesso staff → copia il link e aprilo sul tablet o telefono del locale:
  il dispositivo resta collegato, senza password.
- Lo staff gestisce prenotazioni, sala e clienti; non vede impostazioni e statistiche e non può eliminare.
- "Nuovo link" scollega chi aveva il vecchio; i dispositivi si possono anche scollegare uno per uno.

## Notifiche
- Impostazioni → Notifiche → Attiva, su ogni dispositivo che deve avvisare delle prenotazioni online.
- iPhone/iPad: prima Condividi → "Aggiungi alla schermata Home", poi apri Book-in dall'icona e attiva.

## Primo locale
1. Apri /bookin/ → "Crea un account" (o accedi).
2. Scegli nome e indirizzo della pagina (es. `da-gino`).
3. Impostazioni: tavoli, turni, durate, limite arrivi ogni 15 min, logo, foto, colore.
4. Metti i link per canale su Google (profilo dell'attività → link per le prenotazioni),
   Instagram (bio), Facebook e sito (c'è il codice del pulsante già pronto).
