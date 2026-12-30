-- الجدولة. غيّر السطرين: رابط المشروع وكلمة السر (نفس قيمة CRON_SECRET) ثم شغّله
create extension if not exists pg_cron;
create extension if not exists pg_net;

-- 15 و16 بتوقيت UTC لتغطية التوقيت الصيفي والشتوي، والدالة ترسل فقط لما تكون 6 مساءً في القاهرة
select cron.schedule('tiba-weather-6pm', '0 15,16 * * *', $job$
  select net.http_post(
    url := 'https://azcjkqcgndejojcxkrmo.supabase.co/functions/v1/weather-push',
    headers := '{"Content-Type":"application/json","x-cron-secret":"$Magda&Awd$88"}'::jsonb,
    timeout_milliseconds := 30000);
$job$);

-- للتجربة فوراً: شغّل السطور دي لوحدها (بعد تغيير القيمتين)
-- select net.http_post(
--   url := 'https://azcjkqcgndejojcxkrmo.supabase.co/functions/v1/weather-push?test=1',
--   headers := '{"x-cron-secret":"$Magda&Awd$88"}'::jsonb, timeout_milliseconds := 30000);
-- وبعد دقيقة شوف النتيجة:
-- select status_code, content, error_msg from net._http_response order by id desc limit 1;
