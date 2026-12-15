-- تحديث واحد للقاعدة: رسائل واتساب بقوالب للعميل والمندوب فقط، وموافقة العميل
-- === واتساب: رسائل بقوالب معتمدة للعميل والمندوب فقط ===
alter table orders add column if not exists wa_optin boolean not null default false;
alter table notifications add column if not exists template text;
alter table notifications add column if not exists params jsonb not null default '[]';
alter table notifications add column if not exists error text;
alter table notifications add column if not exists sent_at timestamptz;
alter table notifications add column if not exists wa_message_id text;
alter table notifications alter column body drop not null;
create or replace function q(o_id bigint, aud text, ph text, tpl text, prm jsonb) returns void language sql as $$insert into notifications(order_id,audience,phone,template,params) values(o_id,aud,ph,tpl,prm)$$;
revoke execute on function q(bigint,text,text,text,jsonb) from public, anon, authenticated;
create or replace function create_order(p jsonb) returns bigint language plpgsql security definer set search_path=public as $$
declare oid bigint; it jsonb; iid bigint; i int:=0; c int:=0;
begin
 if app_role() not in('rep','admin') then raise exception 'غير مصرح'; end if;
 insert into orders(rep_id,warehouse_id,customer_name,customer_phone,customer_address,manager_name,manager_phone,issued_on,ship_on,needs_cut,notes,wa_optin)
 values(auth.uid(),(p->>'warehouse_id')::uuid,p->>'customer_name',p->>'customer_phone',p->>'customer_address',p->>'manager_name',p->>'manager_phone',
  coalesce(nullif(p->>'issued_on','')::date,current_date),nullif(p->>'ship_on','')::date,jsonb_array_length(coalesce(p->'cut','[]'))>0,p->>'notes',coalesce((p->>'wa_optin')::boolean,false)) returning id into oid;
 for it in select jsonb_array_elements(coalesce(p->'items','[]')) loop
  i:=i+1;
  insert into order_items(order_id,pos,qty,unit,name,note,send_to_cut) values(oid,i,nullif(it->>'qty','')::numeric,it->>'unit',it->>'name',it->>'note',coalesce((it->>'cut')::boolean,false)) returning id into iid;
  insert into order_prices values(iid,nullif(it->>'price','')::numeric);
 end loop;
 for it in select jsonb_array_elements(coalesce(p->'cut','[]')) loop
  c:=c+1; insert into cut_items(order_id,pos,qty,unit,name,note) values(oid,c,nullif(it->>'qty','')::numeric,it->>'unit',it->>'name',it->>'note');
 end loop;
 insert into order_finance values(oid,nullif(p#>>'{finance,goods_value}','')::numeric,nullif(p#>>'{finance,freight}','')::numeric,p#>>'{finance,freight_basis}',nullif(p#>>'{finance,prev_balance}','')::numeric,p#>>'{finance,payment_method}',p#>>'{finance,payment_note}');
 insert into status_history(order_id,to_status,by_user) values(oid,'review',auth.uid());
 if coalesce((p->>'wa_optin')::boolean,false) then perform q(oid,'customer',p->>'customer_phone','order_received',jsonb_build_array(oid::text)); end if;
 return oid;
end $$;
create or replace function advance_order(p_id bigint, act text, p jsonb default '{}') returns void language plpgsql security definer set search_path=public as $$
declare o orders; r user_role:=app_role(); did uuid; rp text; ns order_status; idt text; cn text;
begin
 select * into o from orders where id=p_id for update;
 if not found or r is null then raise exception 'غير مصرح'; end if;
 select phone into rp from profiles where id=o.rep_id; ns:=o.status; idt:=p_id::text; cn:=o.customer_name;
 if act in('approve','reject') then
  if r not in('accountant','admin') or o.status<>'review' then raise exception 'غير مسموح'; end if;
  if act='approve' then
   ns:='approved';
   if o.wa_optin then perform q(p_id,'customer',o.customer_phone,'order_approved',jsonb_build_array(idt)); end if;
   perform q(p_id,'rep',rp,'rep_approved',jsonb_build_array(idt,cn));
  else ns:='rejected'; perform q(p_id,'rep',rp,'rep_rejected',jsonb_build_array(idt,cn)); end if;
 elsif act='cut_done' then
  if r not in('factory','admin') or not o.needs_cut or o.cut_done or o.status not in('approved','ready') then raise exception 'غير مسموح'; end if;
  update orders set cut_done=true where id=p_id;
  perform q(p_id,'rep',rp,'rep_cut_done',jsonb_build_array(idt,cn));
 elsif act='ready' then
  if r not in('warehouse','admin') or o.status<>'approved' or (o.needs_cut and not o.cut_done) or (r='warehouse' and o.warehouse_id is distinct from app_wh()) then raise exception 'غير مسموح'; end if;
  ns:='ready';
 elsif act='dispatch' then
  if r not in('route','admin') or o.status<>'ready' or coalesce(trim(p->>'driver_name'),'')='' or coalesce(trim(p->>'driver_phone'),'')='' or coalesce(trim(p->>'eta'),'')='' then raise exception 'اكتب اسم المندوب ورقمه واليوم والتاريخ'; end if;
  select id into did from profiles where role='driver' and active and phone is not null and regexp_replace(phone,'\D','','g')=regexp_replace(p->>'driver_phone','\D','','g') limit 1;
  ns:='out'; update orders set driver_id=did,driver_name=trim(p->>'driver_name'),driver_phone=trim(p->>'driver_phone'),eta=trim(p->>'eta') where id=p_id;
  if o.wa_optin then perform q(p_id,'customer',o.customer_phone,'order_out',jsonb_build_array(idt,coalesce(o.customer_address,'العنوان المذكور'),trim(p->>'driver_name'),trim(p->>'driver_phone'),trim(p->>'eta'))); end if;
  perform q(p_id,'rep',rp,'rep_out',jsonb_build_array(idt,trim(p->>'driver_name'),trim(p->>'driver_phone'),trim(p->>'eta')));
 elsif act='deliver' then
  if r not in('driver','route','admin') or o.status<>'out' or (r='driver' and o.driver_id is distinct from auth.uid()) then raise exception 'غير مسموح'; end if;
  ns:='delivered';
  if o.wa_optin then perform q(p_id,'customer',o.customer_phone,'order_delivered',jsonb_build_array(idt)); end if;
  perform q(p_id,'rep',rp,'rep_delivered',jsonb_build_array(idt,cn));
 else raise exception 'إجراء غير معروف'; end if;
 update orders set status=ns,updated_at=now() where id=p_id;
 insert into status_history(order_id,from_status,to_status,by_user,note) values(p_id,o.status,ns,auth.uid(),act);
end $$;
drop function if exists q(bigint,text,text,text);
