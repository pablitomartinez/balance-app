-- ============================================
-- VACATIONS - SCHEMA CORE (PR 1)
-- ============================================
-- Solo tablas nuevas. No se modifica ninguna tabla existente.
-- No se exponen RPCs en este PR: las mutaciones se agregaran en PR 2+
-- detras de funciones SECURITY DEFINER con grants explicitos.
-- Storage se resuelve en PR 5.
--
-- Correcciones documentadas:
--  1) `trip_receipts.payment_id` usa `on delete set null (payment_id)` y no
--     `on delete set null` simple, porque `home_id` es NOT NULL y no debe
--     quedar undefined al borrar un pago.
--  2) El orden de borrado de comprobantes sera: primero eliminar el objeto
--     en Storage (cliente), y solo si tiene exito llamar a
--     `delete_trip_receipt` (PR 5). Asi, un fallo de Storage no destruye
--     los metadatos. Si falla la RPC, el row queda y se puede reintentar.
--  3) `trip_item_options` lleva un indice unico parcial para que la
--     seleccion de alternativas sea segura ante concurrencia; la RPC de PR 3
--     ademas tomara `select ... for update` sobre `trip_items`.
--  4) `payment_status` se mantiene solo por trigger (ver
--     `sync_trip_item_payment_status`) para garantizar coherencia con la
--     suma de pagos, el estimado y el contratado.


-- ============================================
-- TRIPS
-- ============================================

create table public.trips (

    id uuid primary key default gen_random_uuid(),

    home_id uuid not null
        references public.homes(id)
        on delete cascade,

    name text not null
        check (btrim(name) <> ''),

    destination text,

    start_date date not null,

    end_date date not null,

    budget_amount numeric(12, 2) not null default 0
        check (budget_amount >= 0),

    status text not null default 'planning'
        check (
            status in (
                'planning',
                'booked',
                'in_progress',
                'completed',
                'cancelled'
            )
        ),

    created_by uuid not null,

    created_at timestamptz not null default now(),

    updated_at timestamptz not null default now(),

    constraint trips_end_date_after_start_date
        check (end_date >= start_date),

    constraint trips_created_by_home_member_fkey
        foreign key (home_id, created_by)
        references public.home_members (home_id, profile_id),

    -- Soporte para FK compuestas desde tablas hijas.
    constraint trips_id_home_id_key unique (id, home_id)

);


-- ============================================
-- TRIP ITEMS
-- ============================================

create table public.trip_items (

    id uuid primary key default gen_random_uuid(),

    home_id uuid not null,

    trip_id uuid not null,

    item_type text not null
        check (
            item_type in (
                'flight',
                'lodging',
                'rental',
                'ticket',
                'transfer',
                'other'
            )
        ),

    title text not null
        check (btrim(title) <> ''),

    provider text,

    reservation_code text,

    notes text,

    estimated_amount numeric(12, 2) not null default 0
        check (estimated_amount >= 0),

    contracted_amount numeric(12, 2)
        check (contracted_amount >= 0),

    decision_status text not null default 'pending'
        check (
            decision_status in (
                'pending',
                'comparing',
                'decided',
                'discarded'
            )
        ),

    booking_status text not null default 'not_booked'
        check (
            booking_status in (
                'not_booked',
                'reserved',
                'booked',
                'cancelled'
            )
        ),

    -- Estado derivado. Solo lo escribe el trigger
    -- public.sync_trip_item_payment_status().
    payment_status text not null default 'unpaid'
        check (
            payment_status in (
                'unpaid',
                'partial',
                'paid'
            )
        ),

    created_by uuid not null,

    created_at timestamptz not null default now(),

    updated_at timestamptz not null default now(),

    constraint trip_items_trip_home_fkey
        foreign key (trip_id, home_id)
        references public.trips (id, home_id)
        on delete cascade,

    constraint trip_items_created_by_home_member_fkey
        foreign key (home_id, created_by)
        references public.home_members (home_id, profile_id),

    constraint trip_items_id_home_id_key unique (id, home_id)

);


-- ============================================
-- TRIP ITEM OPTIONS
-- ============================================

create table public.trip_item_options (

    id uuid primary key default gen_random_uuid(),

    home_id uuid not null,

    item_id uuid not null,

    label text not null
        check (btrim(label) <> ''),

    provider text,

    url text,

    notes text,

    quoted_amount numeric(12, 2) not null default 0
        check (quoted_amount >= 0),

    is_selected boolean not null default false,

    created_by uuid not null,

    created_at timestamptz not null default now(),

    updated_at timestamptz not null default now(),

    constraint trip_item_options_item_home_fkey
        foreign key (item_id, home_id)
        references public.trip_items (id, home_id)
        on delete cascade,

    constraint trip_item_options_created_by_home_member_fkey
        foreign key (home_id, created_by)
        references public.home_members (home_id, profile_id),

    constraint trip_item_options_id_home_id_key unique (id, home_id)

);

-- Como maximo una alternativa seleccionada por elemento, incluso si dos
-- miembros seleccionan opciones distintas al mismo tiempo.
create unique index trip_item_options_one_selected_per_item
    on public.trip_item_options (item_id)
    where is_selected;


-- ============================================
-- TRIP ITEM PAYMENTS
-- ============================================

create table public.trip_item_payments (

    id uuid primary key default gen_random_uuid(),

    home_id uuid not null,

    item_id uuid not null,

    paid_by uuid not null,

    amount numeric(12, 2) not null
        check (amount > 0),

    payment_date date not null default current_date,

    payment_method text not null default 'other'
        check (
            payment_method in (
                'cash',
                'debit',
                'credit',
                'transfer',
                'mercadopago',
                'other'
            )
        ),

    -- Generada por el cliente. La RPC de PR 4 la usa para idempotencia.
    idempotency_key uuid not null,

    notes text,

    created_by uuid not null,

    created_at timestamptz not null default now(),

    updated_at timestamptz not null default now(),

    constraint trip_item_payments_item_home_fkey
        foreign key (item_id, home_id)
        references public.trip_items (id, home_id)
        on delete cascade,

    constraint trip_item_payments_paid_by_home_member_fkey
        foreign key (home_id, paid_by)
        references public.home_members (home_id, profile_id),

    constraint trip_item_payments_created_by_home_member_fkey
        foreign key (home_id, created_by)
        references public.home_members (home_id, profile_id),

    constraint trip_item_payments_id_home_id_key unique (id, home_id),

    constraint trip_item_payments_idempotency_key_key
        unique (home_id, idempotency_key)

);

-- Objetivo de la FK compuesta de trip_receipts: id ya es PK, pero la
-- triple columna permite verificar item/home del pago referenciado.
create unique index trip_item_payments_id_item_home_key
    on public.trip_item_payments (id, item_id, home_id);


-- ============================================
-- TRIP RECEIPTS (metadata; el archivo va en Storage en PR 5)
-- ============================================

create table public.trip_receipts (

    id uuid primary key default gen_random_uuid(),

    home_id uuid not null,

    item_id uuid not null,

    payment_id uuid,

    -- Formato previsto: home/<home_id>/trip/<trip_id>/item/<item_id>/<uuid>.<ext>
    -- Validado nuevamente en register_trip_receipt (PR 5).
    storage_path text not null
        check (btrim(storage_path) <> ''),

    file_name text not null
        check (btrim(file_name) <> ''),

    content_type text not null
        check (btrim(content_type) <> ''),

    byte_size integer not null
        check (byte_size > 0),

    uploaded_by uuid not null,

    created_at timestamptz not null default now(),

    updated_at timestamptz not null default now(),

    constraint trip_receipts_item_home_fkey
        foreign key (item_id, home_id)
        references public.trip_items (id, home_id)
        on delete cascade,

    -- Solo se anula payment_id: item_id y home_id son NOT NULL y ademas
    -- sostienen la integridad por item y por hogar del comprobante.
    constraint trip_receipts_payment_item_home_fkey
        foreign key (payment_id, item_id, home_id)
        references public.trip_item_payments (id, item_id, home_id)
        on delete set null (payment_id),

    constraint trip_receipts_uploaded_by_home_member_fkey
        foreign key (home_id, uploaded_by)
        references public.home_members (home_id, profile_id),

    constraint trip_receipts_id_home_id_key unique (id, home_id),

    constraint trip_receipts_storage_path_key unique (home_id, storage_path)

);


-- ============================================
-- INDEXES
-- ============================================

create index idx_trips_home_id
    on public.trips(home_id);

create index idx_trips_home_status
    on public.trips(home_id, status);

create index idx_trips_home_start_date
    on public.trips(home_id, start_date);

create index idx_trip_items_trip_home
    on public.trip_items(trip_id, home_id);

create index idx_trip_items_home_type
    on public.trip_items(home_id, item_type);

create index idx_trip_items_home_booking_status
    on public.trip_items(home_id, booking_status);

create index idx_trip_items_home_decision_status
    on public.trip_items(home_id, decision_status);

create index idx_trip_item_options_item_home
    on public.trip_item_options(item_id, home_id);

create index idx_trip_item_payments_item_home_date
    on public.trip_item_payments(item_id, home_id, payment_date desc);

create index idx_trip_item_payments_home_paid_by
    on public.trip_item_payments(home_id, paid_by);

create index idx_trip_receipts_item_home
    on public.trip_receipts(item_id, home_id);

create index idx_trip_receipts_payment_home
    on public.trip_receipts(payment_id, home_id);


-- ============================================
-- UPDATED_AT TRIGGERS
-- ============================================

create trigger update_trips_updated_at
    before update on public.trips
    for each row
    execute procedure public.update_updated_at_column();

create trigger update_trip_items_updated_at
    before update on public.trip_items
    for each row
    execute procedure public.update_updated_at_column();

create trigger update_trip_item_options_updated_at
    before update on public.trip_item_options
    for each row
    execute procedure public.update_updated_at_column();

create trigger update_trip_item_payments_updated_at
    before update on public.trip_item_payments
    for each row
    execute procedure public.update_updated_at_column();

create trigger update_trip_receipts_updated_at
    before update on public.trip_receipts
    for each row
    execute procedure public.update_updated_at_column();


-- ============================================
-- PAYMENT STATUS SYNC
-- ============================================
-- payment_status = f(sum(pagos), estimado, contratado).
-- SECURITY DEFINER para poder leer/actualizar sin depender de RLS de
-- trip_items/trip_item_payments. No se expone como RPC.

create or replace function public.sync_trip_item_payment_status()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$

declare
    v_old_item_id uuid;
    v_old_home_id uuid;
    v_new_item_id uuid;
    v_new_home_id uuid;
    v_target record;
    v_cap numeric(12, 2);
    v_total_paid numeric(12, 2);
    v_new_status text;

begin

    -- Los triggers sobre trip_items solo cambian importes del propio item.
    if tg_table_name = 'trip_items' then
        v_old_item_id := null;
        v_old_home_id := null;
        v_new_item_id := new.id;
        v_new_home_id := new.home_id;
    elsif tg_op = 'INSERT' then
        v_old_item_id := null;
        v_old_home_id := null;
        v_new_item_id := new.item_id;
        v_new_home_id := new.home_id;
    elsif tg_op = 'DELETE' then
        v_old_item_id := old.item_id;
        v_old_home_id := old.home_id;
        v_new_item_id := null;
        v_new_home_id := null;
    else
        -- UPDATE: el pago puede haber cambiado de item o de hogar.
        v_old_item_id := old.item_id;
        v_old_home_id := old.home_id;
        v_new_item_id := new.item_id;
        v_new_home_id := new.home_id;
    end if;

    -- distinct evita recalcular dos veces cuando OLD y NEW son el mismo item.
    -- Orden determinista para no deadlockear cuando un pago cambia de item.
    for v_target in
        select item_id, home_id
        from (
            select distinct item_id, home_id
            from (
                values (v_old_item_id, v_old_home_id),
                       (v_new_item_id, v_new_home_id)
            ) as t(item_id, home_id)
            where item_id is not null
              and home_id is not null
        ) as d
        order by home_id, item_id
    loop

        -- FOR NO KEY UPDATE evita el deadlock con el FOR KEY SHARE que toma
        -- la FK al insertar pagos. El lock se conserva hasta el commit.
        perform 1
        from public.trip_items i
        where i.id = v_target.item_id
          and i.home_id = v_target.home_id
        for no key update;

        if not found then
            continue;
        end if;

        select coalesce(i.contracted_amount, i.estimated_amount)
        into v_cap
        from public.trip_items i
        where i.id = v_target.item_id
          and i.home_id = v_target.home_id;

        if not found then
            continue;
        end if;

        select coalesce(sum(p.amount), 0)
        into v_total_paid
        from public.trip_item_payments p
        where p.item_id = v_target.item_id
          and p.home_id = v_target.home_id;

        if v_total_paid = 0 then
            v_new_status := 'unpaid';
        elsif v_total_paid >= v_cap then
            v_new_status := 'paid';
        else
            v_new_status := 'partial';
        end if;

        -- Solo se escribe payment_status: no dispara de nuevo el trigger de
        -- importes, pero si dispara update_trip_items_updated_at. Por eso
        -- updated_at cambia cuando cambia el estado derivado.
        update public.trip_items
        set payment_status = v_new_status
        where id = v_target.item_id
          and home_id = v_target.home_id
          and payment_status is distinct from v_new_status;

    end loop;

    return null;

end;

$$;

revoke all on function public.sync_trip_item_payment_status()
from public, anon, authenticated;

create trigger sync_trip_item_payment_status_on_payments
    after insert or update or delete on public.trip_item_payments
    for each row
    execute procedure public.sync_trip_item_payment_status();

create trigger sync_trip_item_payment_status_on_amounts
    after update of estimated_amount, contracted_amount on public.trip_items
    for each row
    execute procedure public.sync_trip_item_payment_status();


-- ============================================
-- ROW LEVEL SECURITY
-- ============================================

alter table public.trips enable row level security;
alter table public.trip_items enable row level security;
alter table public.trip_item_options enable row level security;
alter table public.trip_item_payments enable row level security;
alter table public.trip_receipts enable row level security;

-- Sin DML directo: los clientes solo pueden leer. Toda mutacion futura
-- pasara por RPCs SECURITY DEFINER (PR 2 en adelante).
revoke all privileges
    on table public.trips,
             public.trip_items,
             public.trip_item_options,
             public.trip_item_payments,
             public.trip_receipts
    from public, anon, authenticated;

grant select
    on table public.trips,
             public.trip_items,
             public.trip_item_options,
             public.trip_item_payments,
             public.trip_receipts
    to authenticated;

create policy "Members can read home trips"
    on public.trips
    for select
    to authenticated
    using (public.is_home_member(home_id));

create policy "Members can read home trip items"
    on public.trip_items
    for select
    to authenticated
    using (public.is_home_member(home_id));

create policy "Members can read home trip item options"
    on public.trip_item_options
    for select
    to authenticated
    using (public.is_home_member(home_id));

create policy "Members can read home trip item payments"
    on public.trip_item_payments
    for select
    to authenticated
    using (public.is_home_member(home_id));

create policy "Members can read home trip receipts"
    on public.trip_receipts
    for select
    to authenticated
    using (public.is_home_member(home_id));


-- ============================================
-- END OF VACATIONS SCHEMA CORE (PR 1)
-- ============================================
