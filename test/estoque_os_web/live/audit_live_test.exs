defmodule EstoqueOSWeb.AuditLiveTest do
  use EstoqueOSWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import EstoqueOS.CatalogFixtures
  import EstoqueOS.InventoryFixtures

  alias EstoqueOS.Inventory
  alias EstoqueOS.Inventory.Locations

  setup :register_and_log_in_operator

  setup do
    warehouse = location_fixture(%{name: "Estoque Principal", kind: "warehouse"})

    controlled_box = box_fixture(%{code: "AUC1", location_id: warehouse.id})
    controlled = product_fixture(%{name: "Fentanila 50mcg", controlled: true})
    controlled_lot = lot_fixture(%{product_id: controlled.id})

    plain_box = box_fixture(%{code: "AU01", location_id: warehouse.id})
    plain = product_fixture(%{name: "Eletrodo ECG adulto"})
    plain_lot = lot_fixture(%{product_id: plain.id, expires_on: ~D[2029-01-31]})

    for {box, lot, quantity} <- [
          {controlled_box, controlled_lot, 20},
          {plain_box, plain_lot, 300}
        ] do
      {:ok, _} =
        Inventory.post_transaction(%{
          type: "purchase_in",
          user_id: actor_id(),
          entries: [
            %{
              lot_id: lot.id,
              box_id: box.id,
              location_id: warehouse.id,
              quantity: Decimal.new(quantity)
            }
          ]
        })
    end

    %{
      warehouse: warehouse,
      controlled_box: controlled_box,
      plain_box: plain_box,
      plain_lot: plain_lot
    }
  end

  defp position(html, needle) do
    case :binary.match(html, needle) do
      {index, _length} -> index
      :nomatch -> flunk("#{needle} is not on the page")
    end
  end

  describe "index" do
    test "ranks the boxes and says why", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/audit")

      assert html =~ "Mini-auditoria"
      assert html =~ "AUC1"
      assert html =~ "1 item(ns) controlado(s)"
      assert html =~ "nunca contada"

      # The controlled box is listed first.
      assert position(html, "AUC1") < position(html, "AU01")
    end

    test "each box links to its count screen", %{conn: conn, plain_box: box} do
      {:ok, view, _html} = live(conn, ~p"/audit")

      assert view
             |> element(~s{a[href="/boxes/#{box.id}/count"]})
             |> has_element?()
    end

    test "says so when nothing is boxed yet", %{
      conn: conn,
      controlled_box: controlled,
      plain_box: plain
    } do
      for box <- [controlled, plain] do
        for row <- Locations.box_contents(box) do
          {:ok, _} =
            Inventory.post_transaction(%{
              type: "manual_out",
              user_id: actor_id(),
              entries: [
                %{
                  lot_id: row.lot_id,
                  box_id: box.id,
                  location_id: row.location_id,
                  quantity: Decimal.negate(row.quantity)
                }
              ]
            })
        end
      end

      {:ok, _view, html} = live(conn, ~p"/audit")

      assert html =~ "Nenhuma caixa tem estoque ainda"
    end
  end
end
