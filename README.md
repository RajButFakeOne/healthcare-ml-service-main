# Healthcare consultation-duration model: live service

A small web service that predicts how many minutes a doctor's consultation will take, from the
patient's symptom text, age and queue position. It **learns from every appointment the moment it ends**.

- **Model:** online Ridge regression (text is encoded with a stateless hashing vectorizer).
- **Starting data:** `data/appointment_training_data.csv` (850 synthetic appointments).
- **API:** FastAPI, one worker, model kept in memory.

```
Doctor taps "Complete"  ->  appointments.status = 'Completed'
        |                         (consultation_start / consultation_end saved)
        v
Supabase trigger  --POST /train-->  ML service: duration = end - start
                                    -> model updates in ~5 ms, next /predict uses it
Flutter booking   --POST /predict-> instant estimate
```

A background loop also re-reads completed appointments from Supabase every 10 minutes and learns
any it missed (for example a webhook sent while the service was waking up). Every appointment is
learned **once**. After a restart the model rebuilds itself from the seed data plus all completed
appointments in Supabase.

## Supabase connection (optional feature)

Real-time learning needs a working Supabase project. **Without one, the service still runs and
predicts normally** from the seed data; it just does not learn from real appointments
(`GET /health` then shows `"supabase_sync": false`).

To switch it on:

1. **Environment variables** on the service (Render > Environment, or a local `.env`):
   - `SUPABASE_URL`: your project URL (public).
   - `SUPABASE_SERVICE_KEY`: the `service_role` key (Supabase > Project Settings > API).
     Keep it secret: only in the Render dashboard, never in Git or in the app.
2. **Webhook secret.** Copy `WEBHOOK_SECRET` from the Render service's Environment tab and store it in
   Supabase Vault (run STEP 1 in `supabase/ml_webhook.sql`). Both sides must have the same value,
   otherwise `/train` answers `401`.
3. **Trigger.** `supabase/ml_webhook.sql` (STEP 2 and 3) creates the function and trigger that call
   `/train` when an appointment becomes Completed. Set the service URL inside the function.
4. **Check it works:** `GET /health` shows `"supabase_sync": true`. Complete one test appointment and
   open `GET /metrics`: `real_samples` goes up by one.

Tables used: `appointments` (`id`, `status`, `initial_symptom`, `queue_serial`, `consultation_start`,
`consultation_end`) and `patients` (`date_of_birth`).

## Deploy (about 10 minutes)

1. **Push this folder to a GitHub repo** (use a private repo).
2. **Render** -> New -> Blueprint -> pick the repo. When prompted, paste `SUPABASE_SERVICE_KEY`.
   Render auto-generates `WEBHOOK_SECRET`.
3. **Supabase:** complete the "Supabase connection" steps above.
4. **Check it works:** `curl https://<service>.onrender.com/health`, then try a prediction:

   ```bash
   curl -X POST https://<service>.onrender.com/predict \
     -H "Content-Type: application/json" \
     -d '{"symptom": "High-grade fever with chills and body ache", "age": 40, "queue_serial": 1}'
   ```

## API

| Endpoint | Auth | Purpose |
|---|---|---|
| `POST /predict` `{symptom, age?, queue_serial?}` | none | minutes + `model_version` |
| `POST /predict/batch` `{items:[...]}` | none | many predictions in one call |
| `POST /train` | `X-Webhook-Secret` | learn from one finished appointment |
| `POST /admin/reconcile?full=true` | `X-Webhook-Secret` | force a catch-up from Supabase |
| `GET /health`, `GET /metrics` | none | status, counts, live accuracy |

`live_mae_minutes` in `/metrics` is measured on real appointments *before* the model learns from them
(test-then-train), so it is an honest read of how well the model fits your clinic. It stays empty until
the model has learned from at least one real appointment.

## Things worth knowing

- **The starting data is synthetic.** Real visits are weighted 3x (`REAL_SAMPLE_WEIGHT`) so the model
  adapts faster, but expect predictions to settle only after a few dozen real appointments per common
  symptom. Watch `live_mae_minutes`.
- **Bad durations are ignored** (< 2 min or > 90 min, or end before start), e.g. a doctor who forgot to
  press End. Otherwise one 9-hour row would distort every prediction.
- **Run exactly one instance.** The model lives in memory; the Dockerfile and blueprint pin 1 worker/1 instance.
- **Free plan sleeps after 15 min idle** (30-60 s cold start). `starter` avoids it. A missed webhook is
  recovered by the reconcile loop.
- **Privacy:** symptom text, age and appointment timestamps leave Supabase for the ML service. That is
  health-related data, so check this fits your hospital's data-protection obligations. `/predict` is
  open; it takes no names or IDs.

## Develop / test locally

```bash
pip install -r requirements-dev.txt
pytest -q tests
WEBHOOK_SECRET=dev uvicorn app.main:app --reload
```

Then open http://127.0.0.1:8000/docs to try the endpoints in the browser.
