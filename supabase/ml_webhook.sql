-- Real-time learning webhook: Supabase -> POST /train on the ML service.
-- The trigger and function below are already installed in the project
-- (jrfigsdcprtnwjkeeeze). This file documents them so they can be recreated.

-- STEP 1 (run once, by hand): store the shared secret in Vault.
-- Use the SAME value as WEBHOOK_SECRET in the Render service's Environment tab.
-- Do NOT commit the real value to Git.
--
--   select vault.create_secret('PASTE_RENDER_WEBHOOK_SECRET_HERE', 'ml_webhook_secret');
--
-- To change it later:
--   select vault.update_secret(
--     (select id from vault.secrets where name = 'ml_webhook_secret'),
--     'NEW_VALUE', 'ml_webhook_secret');

-- STEP 2: the function that sends one finished appointment to the ML service.
create or replace function public.notify_ml_service()
returns trigger
language plpgsql
security definer
set search_path to 'public', 'extensions', 'vault'
as $$
declare
  v_url    text := 'https://healthcare-ml-service-n45x.onrender.com/train';  -- your Render URL + /train
  v_secret text;
  v_dob    date;
  v_age    int;
begin
  select decrypted_secret into v_secret
  from vault.decrypted_secrets where name = 'ml_webhook_secret' limit 1;

  select p.date_of_birth into v_dob from patients p where p.id = new.patient_id;
  if v_dob is not null then
    v_age := extract(year from age(coalesce(new.consultation_start, now())::date, v_dob));
  end if;

  perform net.http_post(
    url     := v_url,
    headers := jsonb_build_object('Content-Type', 'application/json',
                                  'X-Webhook-Secret', coalesce(v_secret, '')),
    body    := jsonb_build_object(
                 'appointment_id',     new.id::text,
                 'symptom',            new.initial_symptom,
                 'queue_serial',       new.queue_serial,
                 'age',                v_age,
                 'consultation_start', new.consultation_start,
                 'consultation_end',   new.consultation_end),
    timeout_milliseconds := 10000
  );
  return new;
exception when others then
  raise warning 'notify_ml_service failed: %', sqlerrm;  -- never block the doctor's "Complete" tap
  return new;
end;
$$;

-- STEP 3: fire it once, when an appointment becomes Completed with both times saved.
drop trigger if exists trg_notify_ml_service on public.appointments;
create trigger trg_notify_ml_service
  after update of status on public.appointments
  for each row
  when (new.status = 'Completed'
        and old.status is distinct from 'Completed'
        and new.consultation_start is not null
        and new.consultation_end   is not null)
  execute function public.notify_ml_service();
