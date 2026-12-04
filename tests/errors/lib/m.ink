struct Item { id: Int }
fn make(id: Int) -> Item { return Item(id: id) }
fn show(x: Item) -> Str uses io {
  print("item")
  return Str(x.id)
}
