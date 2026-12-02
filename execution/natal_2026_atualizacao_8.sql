-- Natal 2026 — atualização 8 (02/12): substitui a atualização 7 (pode rodar tendo rodado a 7 ou não)
--  * prazo para o dia seguinte passa de 17h para meio-dia
-- Conteúdo da atualização 7:
--  * checkout_finalizar passa a receber todos os dados do fechamento (p_dados) e grava tudo
--    na mesma chamada, sem depender das etapas anteriores terem sido salvas
--  * o número do código usa o maior do dia + 1: contar pedidos repetia o código quando um
--    pedido de teste era excluído no admin, e o pedido seguinte dava erro
-- Rode ANTES de publicar a versão nova do site. A versão atual do site continua funcionando.
BEGIN;

DROP FUNCTION IF EXISTS checkout_finalizar(UUID, UUID, JSONB, NUMERIC);
DROP FUNCTION IF EXISTS checkout_finalizar(UUID, UUID, JSONB, NUMERIC, JSONB);

CREATE FUNCTION checkout_finalizar(p_id UUID, p_token UUID, p_itens JSONB, p_total NUMERIC, p_dados JSONB DEFAULT NULL)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_pedido   pedidos%ROWTYPE;
  v_data     datas_disponiveis%ROWTYPE;
  v_prefixo  TEXT;
  v_dia      TEXT;
  v_seq      INT;
  v_codigo   TEXT;
  r          RECORD;
BEGIN
  -- Uma finalização por vez (evita vender a mesma última unidade duas vezes)
  PERFORM pg_advisory_xact_lock(hashtext('checkout_finalizar'));

  SELECT * INTO v_pedido FROM pedidos WHERE id = p_id AND token = p_token FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'PEDIDO_NAO_ENCONTRADO'; END IF;
  IF status_conta_venda(v_pedido.status) THEN
    RETURN json_build_object('codigo', v_pedido.codigo);   -- clique duplo: devolve o mesmo código
  END IF;

  -- Grava de uma vez os dados do fechamento (modalidade, data, endereço, pagamento...).
  -- Assim o pedido não depende de nenhuma etapa intermediária ter sido salva.
  IF p_dados IS NOT NULL THEN
    PERFORM checkout_atualizar(p_id, p_token, p_dados - 'status');
    SELECT * INTO v_pedido FROM pedidos WHERE id = p_id;
  END IF;
  IF hoje_rio() > COALESCE((SELECT valor::date FROM configuracoes WHERE chave = 'ultimo_dia_pedidos'), '2999-12-31') THEN
    RAISE EXCEPTION 'PEDIDOS_ENCERRADOS';
  END IF;
  IF jsonb_typeof(p_itens) <> 'array' OR jsonb_array_length(p_itens) = 0 THEN
    RAISE EXCEPTION 'CARRINHO_VAZIO';
  END IF;

  IF v_pedido.tipo_entrega IS NULL
     OR (v_pedido.tipo_entrega <> 'entrega' AND v_pedido.tipo_entrega NOT LIKE 'retirada%') THEN
    RAISE EXCEPTION 'MODALIDADE_INVALIDA';
  END IF;

  -- Data: precisa estar liberada para a modalidade escolhida
  SELECT * INTO v_data FROM datas_disponiveis WHERE data = v_pedido.data_entrega AND ativo;
  IF NOT FOUND
     OR (v_pedido.tipo_entrega = 'entrega'      AND NOT COALESCE(v_data.permite_entrega,  TRUE))
     OR (v_pedido.tipo_entrega LIKE 'retirada%' AND NOT COALESCE(v_data.permite_retirada, TRUE)) THEN
    RAISE EXCEPTION 'DATA_INDISPONIVEL';
  END IF;

  -- Regra geral: até meio-dia vale para o dia seguinte; depois, só a partir de 2 dias
  IF (v_pedido.data_entrega < hoje_rio()
       + (CASE WHEN extract(hour FROM now() AT TIME ZONE 'America/Sao_Paulo') < 12 THEN 1 ELSE 2 END)) THEN
    RAISE EXCEPTION 'DATA_INDISPONIVEL';
  END IF;

  -- Antecedência e limite por produto
  FOR r IN
    SELECT p.id, p.nome, p.antecedencia_dias, p.limite_unidades,
           SUM((it->>'quantidade')::INT) AS qtd
    FROM jsonb_array_elements(p_itens) it
    JOIN produtos p ON p.id = NULLIF(it->>'produto_id','')::UUID
    GROUP BY p.id, p.nome, p.antecedencia_dias, p.limite_unidades
  LOOP
    IF r.antecedencia_dias IS NOT NULL
       AND v_pedido.data_entrega < hoje_rio() + r.antecedencia_dias THEN
      RAISE EXCEPTION 'ANTECEDENCIA:%:%', r.nome, r.antecedencia_dias;
    END IF;
    IF r.limite_unidades IS NOT NULL THEN
      IF r.qtd > (SELECT restante FROM estoque_restante() e WHERE e.produto_id = r.id) THEN
        RAISE EXCEPTION 'ESGOTADO:%:%', r.nome,
          (SELECT restante FROM estoque_restante() e WHERE e.produto_id = r.id);
      END IF;
    END IF;
  END LOOP;

  -- Itens
  INSERT INTO pedido_itens (pedido_id, tipo, produto_id, nome, variacao, quantidade,
                            preco_unitario, preco_total, config_caixa)
  SELECT p_id,
         COALESCE(it->>'tipo', 'produto'),
         NULLIF(it->>'produto_id','')::UUID,
         left(it->>'nome', 200),
         it->>'variacao',
         (it->>'quantidade')::INT,
         (it->>'preco_unitario')::NUMERIC,
         (it->>'preco_total')::NUMERIC,
         it->'config_caixa'
  FROM jsonb_array_elements(p_itens) it;

  -- Código: SFN-AAAAMMDD-NNNN
  v_prefixo := COALESCE((SELECT valor FROM configuracoes WHERE chave = 'prefixo_codigo'), 'SF');
  v_dia     := to_char(hoje_rio(), 'YYYYMMDD');
  -- Maior número do dia + 1 (contar os pedidos repetia códigos quando um pedido era excluído)
  SELECT COALESCE(MAX(NULLIF(split_part(codigo, '-', 3), '')::INT), 0) + 1 INTO v_seq
  FROM pedidos WHERE codigo LIKE v_prefixo || '-' || v_dia || '-%';
  v_codigo  := v_prefixo || '-' || v_dia || '-' || lpad(v_seq::TEXT, 4, '0');

  UPDATE pedidos
  SET status = 'finalizado', codigo = v_codigo, total = p_total, updated_at = now()
  WHERE id = p_id;

  RETURN json_build_object('codigo', v_codigo);
END $$;

REVOKE ALL ON FUNCTION checkout_finalizar(UUID, UUID, JSONB, NUMERIC, JSONB) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION checkout_finalizar(UUID, UUID, JSONB, NUMERIC, JSONB) TO anon, authenticated;

UPDATE faqs SET resposta = 'Pães de mel, caixinhas e bolos: até o meio-dia do dia anterior. Sobremesas de Natal: com 5 dias de antecedência.'
WHERE campanha = 'natal-2026' AND pergunta = 'Qual a antecedência para encomendar?';

NOTIFY pgrst, 'reload schema';

COMMIT;
