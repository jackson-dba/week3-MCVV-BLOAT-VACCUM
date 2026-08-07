SELECT 
    relname AS nome_da_tabela,
    n_live_tup AS linhas_vivas,
    n_dead_tup AS linhas_mortas,
    round(((n_dead_tup::float / nullif(n_live_tup+n_dead_tup,0)::float)*100)::numeric, 2) AS pct_bloat,
    last_autovacuum,
    autovacuum_count
FROM pg_stat_user_tables 
WHERE relname = 'tb_clientes_ativos';

