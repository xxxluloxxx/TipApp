-- =============================================================================
-- pay_fixed_expense_instance_time
-- -----------------------------------------------------------------------------
-- Al marcar un gasto fijo como pagado el usuario ahora también elige la hora
-- (por defecto la actual, editable). El RPC gana `p_expense_time time default
-- null` y la guarda en `expenses.expense_time` (columna ya existente, ver
-- 20260721091000_expenses_incomes_add_time.sql). NULL = sin hora.
--
-- Cambiar la lista de parámetros de una función en Postgres crea una SOBRECARGA
-- (no reemplaza), y PostgREST se queja de ambigüedad con llamadas por nombre,
-- así que se elimina la firma vieja y se recrea. El resto del cuerpo queda igual
-- que en 20260720090400_pay_fixed_expense_instance_function.sql.
-- =============================================================================

drop function if exists public.pay_fixed_expense_instance(uuid, uuid, numeric, date, text);

create function public.pay_fixed_expense_instance(
  p_instance_id uuid,
  p_account_id uuid,
  p_amount numeric default null,
  p_expense_date date default (now() at time zone 'utc')::date,
  p_description text default null,
  p_expense_time time default null
)
returns uuid
language plpgsql
security invoker
set search_path = public
as $$
declare
  v_user_id uuid := auth.uid();
  v_fixed_expense_id uuid;
  v_status text;
  v_existing_expense_id uuid;
  v_category_id uuid;
  v_template_amount numeric(12, 2);
  v_name text;
  v_amount numeric(12, 2);
  v_description text;
  v_expense_id uuid;
begin
  if v_user_id is null then
    raise exception 'pay_fixed_expense_instance requiere un usuario autenticado';
  end if;

  select fei.fixed_expense_id, fei.status, fei.expense_id,
         fe.category_id, fe.amount, fe.name
  into v_fixed_expense_id, v_status, v_existing_expense_id,
       v_category_id, v_template_amount, v_name
  from public.fixed_expense_instances fei
  join public.fixed_expenses fe on fe.id = fei.fixed_expense_id
  where fei.id = p_instance_id
    and fei.user_id = v_user_id;

  if not found then
    raise exception 'fixed_expense_instance % no encontrada o no pertenece al usuario', p_instance_id;
  end if;

  if v_status = 'paid' then
    raise exception 'La instancia % ya está pagada (expense_id %); no se puede volver a pagar', p_instance_id, v_existing_expense_id;
  end if;

  if p_amount is not null and p_amount <= 0 then
    raise exception 'El monto del pago debe ser positivo (amount > 0), recibido %', p_amount;
  end if;

  v_amount := coalesce(p_amount, v_template_amount);
  v_description := coalesce(p_description, v_name);

  insert into public.expenses (user_id, category_id, account_id, amount, expense_date, expense_time, description)
  values (v_user_id, v_category_id, p_account_id, v_amount, p_expense_date, p_expense_time, v_description)
  returning id into v_expense_id;

  update public.fixed_expense_instances
  set status = 'paid',
      expense_id = v_expense_id,
      paid_at = now()
  where id = p_instance_id;

  return v_expense_id;
end;
$$;

comment on function public.pay_fixed_expense_instance is 'Marca una fixed_expense_instance como pagada, generando una fila REAL de expenses (con su cuenta, categoría de la plantilla y hora opcional) de forma atómica. NO idempotente: llamar sobre una instancia ya paid lanza excepción. SECURITY INVOKER: respeta RLS, la validación de account_id/category_id la hace expenses_validate_owner_trigger en el propio insert.';

grant execute on function public.pay_fixed_expense_instance(uuid, uuid, numeric, date, text, time) to authenticated;

notify pgrst, 'reload schema';
