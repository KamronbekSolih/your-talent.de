-- Adds Telegram notifications alongside the existing Resend email
-- notifications (see notify_new_submission from the email_notifications /
-- harden_notification_trigger migrations). Both channels now fire from the
-- same trigger on new applications and new Aloqa/Kontakt messages.
--
-- The bot token lives in Supabase Vault (secret name 'telegram_bot_token')
-- and is never stored in the codebase. The chat id below is not sensitive
-- (just a numeric address) so it's a literal; update it here if the
-- recipient should change.

create or replace function public.send_telegram_notification(message text)
returns void
language plpgsql
security definer
set search_path = public, vault, net
as $$
declare
  bot_token text;
begin
  select decrypted_secret into bot_token
  from vault.decrypted_secrets
  where name = 'telegram_bot_token'
  order by created_at desc
  limit 1;

  if bot_token is null then
    return;
  end if;

  perform net.http_post(
    url := 'https://api.telegram.org/bot' || bot_token || '/sendMessage',
    headers := jsonb_build_object('Content-Type', 'application/json'),
    body := jsonb_build_object(
      'chat_id', 873183361,
      'text', message
    )
  );
end;
$$;

create or replace function public.notify_new_submission()
returns trigger
language plpgsql
security definer
set search_path = 'public', 'vault', 'extensions'
as $function$
declare
  api_key text;
  notify_email text;
  subject text;
  html_body text;
  vacancy_title text;
  tg_message text;
begin
  select decrypted_secret into api_key
    from vault.decrypted_secrets where name = 'resend_api_key'
    order by created_at desc limit 1;
  select decrypted_secret into notify_email
    from vault.decrypted_secrets where name = 'notification_email'
    order by created_at desc limit 1;

  if tg_table_name = 'applications' then
    select title into vacancy_title from public.vacancies where id = new.vacancy_id;
    subject := 'Neue Bewerbung: ' || coalesce(new.full_name, '') || ' (' || coalesce(vacancy_title, 'Unbekannte Stelle') || ')';
    html_body := format(
      '<h2>Neue Bewerbung</h2><p><strong>Stelle:</strong> %s</p><p><strong>Name:</strong> %s</p><p><strong>E-Mail:</strong> %s</p><p><strong>Telefon:</strong> %s</p><p><strong>Nachricht:</strong> %s</p>',
      coalesce(vacancy_title, '-'), coalesce(new.full_name, ''), coalesce(new.email, ''), coalesce(new.phone, '-'), coalesce(new.message, '-')
    );
    tg_message := '🆕 Yangi ariza!' || chr(10) ||
      'Vakansiya: ' || coalesce(vacancy_title, 'Noma''lum') || chr(10) ||
      'Ism: ' || coalesce(new.full_name, '') || chr(10) ||
      'Email: ' || coalesce(new.email, '') ||
      case when coalesce(new.phone, '') <> '' then chr(10) || 'Telefon: ' || new.phone else '' end ||
      case when coalesce(new.message, '') <> '' then chr(10) || 'Xabar: ' || new.message else '' end;
  elsif tg_table_name = 'contact_messages' then
    subject := 'Neue Kontaktanfrage: ' || coalesce(new.name, '');
    html_body := format(
      '<h2>Neue Kontaktanfrage</h2><p><strong>Name:</strong> %s</p><p><strong>E-Mail:</strong> %s</p><p><strong>Nachricht:</strong> %s</p>',
      coalesce(new.name, ''), coalesce(new.email, ''), coalesce(new.message, '-')
    );
    tg_message := '📩 Yangi xabar (Aloqa)!' || chr(10) ||
      'Ism: ' || coalesce(new.name, '') || chr(10) ||
      'Email: ' || coalesce(new.email, '') || chr(10) ||
      'Xabar: ' || coalesce(new.message, '-');
  else
    return new;
  end if;

  if api_key is not null and notify_email is not null then
    perform net.http_post(
      url := 'https://api.resend.com/emails',
      headers := jsonb_build_object('Authorization', 'Bearer ' || api_key, 'Content-Type', 'application/json'),
      body := jsonb_build_object(
        'from', 'your-talent.de <onboarding@resend.dev>',
        'to', jsonb_build_array(notify_email),
        'subject', subject,
        'html', html_body
      )
    );
  end if;

  perform public.send_telegram_notification(tg_message);

  return new;
end;
$function$;
