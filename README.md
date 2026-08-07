# 🐘 PostgreSQL Advanced Engineering Lab: MVCC, Bloat Mitigation & Autovacuum Tuning

[![PostgreSQL](https://shields.io)](https://postgresql.org)
[![Ubuntu](https://shields.io)](https://ubuntu.com)
[![DBA](https://shields.io)]()

## 🧠 1. Resumo Executivo e Arquitetura do MVCC
Este repositório documenta a execução de um laboratório avançado de tuning de banco de dados focado em mitigar a degradação de performance por inchaço de arquivos físicos (*Table Bloat*). 

O PostgreSQL gerencia a concorrência através do **MVCC (Multi-Version Concurrency Control)**. Sob este mecanismo, operações de escrita operam sob as seguintes regras de baixo nível:
* **DELETE:** O registro não é removido do disco; o cabeçalho oculto `xmax` é marcado com o ID da transação corrente, tornando a tupla "morta" (*dead tuple*) para transações futuras.
* **UPDATE:** É tratado semanticamente como um `DELETE` da tupla antiga seguido pelo `INSERT` da nova versão da linha em uma nova página de disco.

Em ambientes de alta taxa de escrita (OLTP), se o motor de limpeza automatizada (**Autovacuum**) for negligenciado, o acúmulo de tuplas mortas gera fragmentação severa de disco, forçando o planejador de consultas a realizar I/O excessivo de páginas inúteis durante um *Sequential Scan*.

---

## 🛠️ 2. Guia Passo a Passo da Execução do Laboratório

### Passo 2.1: Isolamento do Ambiente e Criação da Estrutura
Para garantir a integridade da telemetria, criamos um banco de dados dedicado e uma tabela simulando dados financeiros transacionais:

```bash
# Criação do cluster de testes conectado à base nativa
sudo -u postgres psql -d postgres -c "CREATE DATABASE lab_performance_tuning;"

# Criação da DDL da tabela de clientes ativos
sudo -u postgres psql -d lab_performance_tuning -c "
CREATE TABLE tb_clientes_actifs (
    id SERIAL PRIMARY KEY,
    nome VARCHAR(100),
    saldo_atual NUMERIC(15,2),
    data_atualizacao TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);"
```

### Passo 2.2: Injeção de Dados e Coleta de Baseline Estático
Simulamos a carga inicial de **500.000 registros** utilizando a função nativa `generate_series`. Logo após, extraímos o tamanho real de armazenamento consumido no sistema de arquivos do Linux:

```bash
# Ingestão massiva de 500k linhas
sudo -u postgres psql -d lab_performance_tuning -c "
INSERT INTO tb_clientes_actifs (nome, saldo_atual, data_atualizacao)
SELECT 'Cliente ID ' || i, (random() * 10000)::numeric(15,2), clock_timestamp()
FROM generate_series(1, 500000) AS i;"

# Coleta das métricas de Baseline (Tamanho em Disco)
sudo -u postgres psql -d lab_performance_tuning -c "
SELECT 
    pg_size_pretty(pg_relation_size('tb_clientes_actifs')) AS tam_tabela,
    pg_size_pretty(pg_total_relation_size('tb_clientes_actifs')) AS tam_total_com_indices;"
```
* **Métrica Base obtida:** Tabela limpa com **33 MB** (Tamanho total com índices de **43 MB**).

### Passo 2.3: Injeção de Carga de Estresse e Geração de Bloat Bruto
Provocamos um cenário de degradação ao forçar uma atualização em 100% da tabela simultaneamente, duplicando as versões das linhas conforme a mecânica do MVCC:

```bash
# Execução do UPDATE sem cláusula restritiva (Ataque Massivo)
sudo -u postgres psql -d lab_performance_tuning -c "UPDATE tb_clientes_actifs SET saldo_atual = saldo_atual * 1.05;"

# Medição do Inchaço Físico pós-transação
sudo -u postgres psql -d lab_performance_tuning -c "SELECT pg_size_pretty(pg_total_relation_size('tb_clientes_actifs')) AS tam_total_pos_update;"
```
* **Impacto observado:** O tamanho total do arquivo saltou para **87 MB** (Duplicação exata de espaço alocado física e desnecessariamente no Linux).

### Passo 2.4: Diagnóstico e Telemetria via Catálogo Estatístico
Utilizamos as tabelas de metadados do PostgreSQL para auditar o percentual analítico de Bloat contido nas páginas de dados:

```bash
sudo -u postgres psql -d lab_performance_tuning -c "
SELECT 
    relname, 
    n_live_tup, 
    n_dead_tup, 
    round(((n_dead_tup::float / nullif(n_live_tup+n_dead_tup,0)::float)*100)::numeric, 2) as pct_bloat 
FROM pg_stat_user_tables 
WHERE relname = 'tb_clientes_actifs';"
```
* **Resultado do Diagnóstico:** Constatadas **500.000 tuplas mortas** residindo no disco, representando um índice crítico de **50.00% de Bloat**.

---

## ⚙️ 3. Engenharia de Parâmetros e Tuning do Autovacuum

As configurações nativas do PostgreSQL priorizam conservação extrema de hardware legível. Para cenários corporativos reais, calibramos o comportamento do motor do `autovacuum` utilizando diretrizes de alta agressividade e responsividade.

Aplicamos as alterações no cluster usando ferramentas de configuração em nível de sistema do Ubuntu:

```bash
# Aumenta workers simultâneos de manutenção preventiva
sudo pg_conftool SET autovacuum_max_workers 5

# Reduz o intervalo de varredura do cluster de 1 min para 15 segundos
sudo pg_conftool SET autovacuum_naptime 15s

# Dispara a limpeza quando apenas 5% das linhas da tabela forem modificadas (Padrão: 20%)
sudo pg_conftool SET autovacuum_vacuum_scale_factor 0.05

# Dispara a reanálise estatística para o planejador com 2% de alterações (Padrão: 10%)
sudo pg_conftool SET autovacuum_analyze_scale_factor 0.02

# Reduz a penalidade de espera por custo de I/O de throttling (Padrão: 2ms/20ms dependendo da versão)
sudo pg_conftool SET autovacuum_vacuum_cost_delay 2ms

# Multiplica a capacidade de processamento de I/O permitido por ciclo de trabalho
sudo pg_conftool SET autovacuum_vacuum_cost_limit 1000

# Habilita o rastreamento em nível de log para qualquer execução do processo
sudo -u postgres psql -d lab_performance_tuning -c "ALTER SYSTEM SET log_autovacuum_min_duration = 0;"

# Aplica as configurações na memória do processo de forma limpa (Sem Downtime)
sudo systemctl reload postgresql
```

---

## 📊 4. Validação Técnica dos Resultados

Com a nova arquitetura reativa ativada, geramos uma nova onda de estresse simulada de escrita agressiva. 

Ao interrogar a tabela de auditoria estatística após **16 segundos** da execução do comando destrutivo, colhemos o seguinte relatório de saúde gerado pela memória operacional do PostgreSQL:

```sql
 relname           | last_autovacuum                | vacuum_count | autovacuum_count
-------------------+--------------------------------+--------------+------------------
 tb_clientes_actifs| 2026-08-06 21:50:32.483561-03  |            0 |                3
```

### Conclusões do Experimento:
1. **Redução Drástica do Tempo de Resposta:** O ciclo completo de identificação do lixo, análise de custos de I/O e desalocação lógica das páginas em disco caiu de **~1 minuto (padrão)** para **menos de 16 segundos**.
2. **Estabilização do Armazenamento:** As tuplas mortas caíram instantaneamente para **0**, reestabelecendo a saúde da tabela para **0.00% de Bloat** residual e garantindo o reaproveitamento das páginas físicas do Linux para futuros `INSERTs` e `UPDATEs` sem a necessidade de expansão de storage físico.

---
**Desenvolvido por [jackson lucas ritzel kunzler]**  
*Especialista em Engenharia de Infraestrutura de Dados e Administração de Ambientes Críticos Relacionais.*

