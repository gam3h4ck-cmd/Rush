-- =====================================================================
-- BOOK-IN · cron: chiama la funzione "bookin" ogni minuto
-- (notifiche allo staff + email di conferma, promemoria, recensione).
-- Riusa il comando del cron di Rush ("rush-promemoria"): stesso indirizzo
-- del progetto e stesso segreto x-cron-secret, cambia solo la funzione,
-- con 30 secondi di attesa invece dei 5 predefiniti.
-- Nessun segreto è scritto in questo file. Si può rilanciare.
-- =====================================================================
select cron.schedule(
  'bookin-email',
  '* * * * *',
  replace(replace((select command from cron.job where jobname = 'rush-promemoria'),
    '/functions/v1/Notifie', '/functions/v1/bookin'),
    'body :=', 'timeout_milliseconds := 30000, body :=')
)
where (select command from cron.job where jobname = 'rush-promemoria') like '%/functions/v1/Notifie%';

-- controllo: deve comparire una riga "bookin-email"
select jobname, schedule, active from cron.job where jobname in ('rush-promemoria', 'bookin-email');
